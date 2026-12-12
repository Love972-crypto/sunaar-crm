// Task-reminder sweeper (apptask Day 17 · §7.8).
//
// An in-process setInterval loop (NO Redis/BullMQ — none installed) that fans out
// due reminders: for each pending row whose fire_at has passed it writes an in-app
// notification, pushes via FCM, and flips the row terminal.
//
// Cross-tenant by design, so it runs on `adminPool` (anvatrix_platform_app — the
// platform_all_* RLS policies / owner BYPASSRLS let it read every tenant's rows).
// It must NEVER use a request's req.db (that is pinned to one tenant). The
// claim/tick functions take an optional { tenantId } so a TEST can scope the sweep
// to its own fixtures and never touch real tenants' rows; production calls pass none.
//
// Correctness / delivery:
//   • Each row is claimed + the in-app notification written + the row flipped, all
//     in ONE short transaction with `FOR UPDATE … SKIP LOCKED`, so overlapping
//     ticks / multiple instances can never double-claim a row.
//   • The FCM push happens AFTER COMMIT (lock + DB connection already released) — so
//     a slow multi-token push never holds a row lock or an idle-in-txn connection
//     open (which Neon would terminate). Fire-once: the durable channel is the
//     in-app notifications row; a push failure is a logged soft-fail.
//   • processOne() returns 'handled' | 'empty' | 'error'. tick() CONTINUES on
//     'error' (so one bad row can't stall the whole cross-tenant sweep) and breaks
//     only on 'empty'. A failed row's attempts is bumped in a separate txn and,
//     once it reaches maxAttempts, sidelined to 'skipped' so it leaves the hot
//     index; the claim query also backs a failed row off by `attempts` minutes.
//   • `running` guards against a slow tick overlapping the next interval; stop()
//     awaits the in-flight tick so shutdown never races pool.end().
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');

const { batchLimit, dedupMinutes, maxAttempts } = config.reminders;

let timer = null;
let running = false; // in-process overlap guard
let active = null; // the in-flight tick() promise (so stop() can await it)

// Notification copy + §7.8 event_type per kind.
function copy(kind, taskTitle) {
  const body = taskTitle || 'Untitled task';
  return kind === 'due'
    ? { eventType: 'task.due_now', title: 'Task due now', body, priority: 'HIGH' }
    : { eventType: 'task.due_1h', title: 'Task due soon', body, priority: 'MED' };
}

// Bump a failed row's attempt counter in its OWN committed txn (the failing client
// is unusable). At maxAttempts the row is sidelined to 'skipped' so it falls out of
// the hot partial index and can never head-of-line-block the queue forever.
async function bumpAttempt(row) {
  if (!row || !row.id) return;
  try {
    await adminPool.query(
      `UPDATE anvatrix.task_reminders
          SET attempts = attempts + 1,
              status   = CASE WHEN attempts + 1 >= $2 THEN 'skipped'::anvatrix.reminder_status ELSE status END,
              sent_at  = CASE WHEN attempts + 1 >= $2 THEN now() ELSE sent_at END
        WHERE id = $1 AND status = 'pending'`,
      [row.id, maxAttempts]
    );
  } catch (e) {
    logger.warn({ err: e.message, reminderId: row.id }, '[reminders] could not bump attempts');
  }
}

// Claim and process exactly ONE due reminder. Returns:
//   'handled' — a row was sent / cancelled / skipped
//   'empty'   — nothing was due (stop the batch)
//   'error'   — this row failed (keep going; it was backed off / sidelined)
async function processOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  let row = null;
  let push = null; // captured AFTER commit for the out-of-txn FCM send
  try {
    await client.query('BEGIN');

    const params = [];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND r.tenant_id = $${params.length}`;
    }
    // Oldest due, unsent reminder; lock it so a concurrent tick skips it. A row that
    // previously errored (attempts > 0) is backed off by `attempts` minutes so it
    // can't be re-claimed every tick and block rows behind it.
    const { rows } = await client.query(
      `SELECT r.id, r.tenant_id, r.user_id, r.task_id, r.kind, r.due_at_snapshot,
              t.title, t.due_at, t.status
         FROM anvatrix.task_reminders r
         JOIN anvatrix.tasks t ON t.id = r.task_id AND t.tenant_id = r.tenant_id
        WHERE r.status = 'pending' AND r.fire_at <= now()${tenantClause}
          AND (r.attempts = 0 OR r.fire_at < now() - (r.attempts * interval '1 minute'))
        ORDER BY r.fire_at, r.id
        LIMIT 1
        FOR UPDATE OF r SKIP LOCKED`,
      params
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    row = rows[0];

    // Staleness guard: task went terminal, or its due_at moved since we scheduled
    // (due_at_snapshot mismatch) → this reminder is obsolete; cancel it.
    const stale =
      row.status === 'completed' ||
      row.status === 'cancelled' ||
      !row.due_at ||
      new Date(row.due_at).getTime() !== new Date(row.due_at_snapshot).getTime();
    if (stale) {
      await client.query(`UPDATE anvatrix.task_reminders SET status = 'cancelled' WHERE id = $1`, [row.id]);
      await client.query('COMMIT');
      return 'handled';
    }

    // §7.8 dedup: don't fire 'due' if the 'early' nudge for this task already sent
    // within the dedup window (avoids a double-buzz for a task due < lead-time out).
    if (row.kind === 'due') {
      const dup = await client.query(
        `SELECT 1 FROM anvatrix.task_reminders
          WHERE task_id = $1 AND kind = 'early' AND status = 'sent'
            AND sent_at >= now() - ($2::int * interval '1 minute')
          LIMIT 1`,
        [row.task_id, dedupMinutes]
      );
      if (dup.rowCount > 0) {
        await client.query(
          `UPDATE anvatrix.task_reminders SET status = 'skipped', sent_at = now(), attempts = attempts + 1 WHERE id = $1`,
          [row.id]
        );
        await client.query('COMMIT');
        return 'handled';
      }
    }

    // Recipient's live device tokens (RLS-forced table; adminPool sees all tenants
    // via platform_all_* / owner — tenant_id is filtered explicitly).
    const tk = await client.query(
      `SELECT fcm_token FROM anvatrix.device_tokens
        WHERE user_id = $1 AND tenant_id = $2 AND is_active = TRUE`,
      [row.user_id, row.tenant_id]
    );
    const tokens = tk.rows.map((x) => x.fcm_token);

    const { eventType, title, body, priority } = copy(row.kind, row.title);
    const deepLink = `anvatrix://tasks/${row.task_id}`;

    // Durable in-app notification (written regardless of push outcome).
    await client.query(
      `INSERT INTO anvatrix.notifications
         (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
      [row.tenant_id, row.user_id, eventType, title, body, deepLink, { task_id: row.task_id, kind: row.kind }, priority]
    );

    // Flip terminal BEFORE the network call, then COMMIT — releases the row lock and
    // the DB connection so the FCM round-trip happens out-of-txn (fire-once).
    await client.query(
      `UPDATE anvatrix.task_reminders SET status = 'sent', sent_at = now(), attempts = attempts + 1 WHERE id = $1`,
      [row.id]
    );
    await client.query('COMMIT');

    // Gate the PUSH on the user's prefs (muted event / quiet hours). The in-app
    // notification above is written regardless — this only suppresses the FCM push.
    if (tokens.length > 0 &&
        (await pushAllowed(adminPool, row.tenant_id, row.user_id, eventType))) {
      push = { tokens, eventType, title, body, deepLink, taskId: row.task_id };
    }
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, reminderId: row && row.id }, '[reminders] processOne failed');
    await bumpAttempt(row); // separate txn; sidelines the row at maxAttempts
    return 'error';
  } finally {
    client.release();
  }

  // ── post-commit, best-effort push (lock + connection already released) ──
  if (push) {
    try {
      const result = await sendToTokens({
        tokens: push.tokens,
        title: push.title,
        body: push.body,
        data: { type: push.eventType, task_id: push.taskId, deep_link: push.deepLink },
      });
      if (result.dead && result.dead.length > 0) {
        await adminPool.query(
          `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
          [result.dead]
        );
      }
    } catch (e) {
      logger.warn({ err: e.message }, '[reminders] FCM send failed (soft)');
    }
  }
  return 'handled';
}

// One sweep: drain up to batchLimit due reminders. Continues past a failing row so
// one bad reminder can't stall the whole (cross-tenant) sweep; stops at the first
// empty claim. Pass { tenantId } to scope to a single tenant (tests only).
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    for (let i = 0; i < batchLimit; i += 1) {
      const outcome = await processOne(opts);
      if (outcome === 'empty') break; // nothing more is due
      if (outcome === 'handled') processed += 1;
      // 'error' → keep going so other rows still get processed this tick
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so test requires of the app
// (which never call start()) don't spin up a background timer. unref() so a pending
// tick never holds the process open at shutdown.
function start() {
  if (timer || !config.reminders.sweeperEnabled) return;
  timer = setInterval(() => {
    // Skip if a prior tick is still draining — and crucially do NOT overwrite the
    // tracked `active` promise with a no-op tick (one that would `return 0` on the
    // running-guard), or stop() could miss the real in-flight tick and race pool.end().
    // `running` is set synchronously at the start of tick(), before its first await,
    // so it is reliably visible to this next-macrotask callback.
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[reminders] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.reminders.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.reminders.sweepIntervalMs }, '[reminders] sweeper started');
}

// Stop the interval AND await any in-flight tick, so a caller (graceful shutdown)
// can be sure no processOne() will connect() after the pools start closing.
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

module.exports = { tick, processOne, start, stop };
