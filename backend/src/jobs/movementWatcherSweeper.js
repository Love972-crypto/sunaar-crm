// GPStacking Phase 4 — movement watcher. An in-process setInterval loop (mirrors
// staleAttendanceSweeper: overlap guard + unref + awaitable stop + pre-migration gate). Each tick,
// cross-tenant on the RLS-bypassing adminPool, does three things for ACTIVE movement sessions:
//
//   1) PARENT-CLOSE force-complete — a trip hangs off an OPEN attendance day. When that attendance row
//      closes (punched out / auto-closed / missing_punch_out), the trip is stranded → force it to
//      'auto_completed' (reason parent_attendance_closed). This ALSO revokes its upload token, because
//      the ingest route rejects once the session leaves 'active'.
//   2) OFFLINE / RESUMED alerts — if the last fix is older than max(three 60-second control
//      heartbeats, tenant offline_alert_minutes), alert the employee ONCE. A control heartbeat proves
//      communication only and never masks missing GPS fixes. Fire-once state is the last relevant
//      offline/resumed transition; unrelated lifecycle actions are ignored.
//   3) RETENTION purge — delete raw movement_points past the tenant's point_retention_days window.
//
// (Long-halt — stationary WITH fixes still arriving — is a follow-up; it needs stop-detection, deferred.)
//
// The alert is a durable in-app notification row + a best-effort post-commit FCM push (mirrors
// attendanceReminderSweeper). Event `movement.tracking_alert`; the payload.kind disambiguates
// gps_offline / resumed / auto_completed. tick({ tenantId }) lets a TEST scope to its own fixtures.
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');
const realtime = require('../services/realtime');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)
let tablesReady = null; // pre-migration gate cache (true once movement_sessions exists)
let gateLogged = false;

const EVENT = 'movement.tracking_alert';
const CONTROL_HEARTBEAT_INTERVAL_SECONDS = 60;
const MIN_OFFLINE_HEARTBEAT_INTERVALS = 3;
const MIN_OFFLINE_MINUTES = Math.ceil(
  (CONTROL_HEARTBEAT_INTERVAL_SECONDS * MIN_OFFLINE_HEARTBEAT_INTERVALS) / 60
);

// Best-effort FCM push to the EMPLOYEE, AFTER the durable notification row already committed. Soft:
// a failure here never rolls back or re-fires the alert (the in-app row is the source of truth).
async function pushFcm({ tenantId, userId, title, body, deepLink }) {
  try {
    if (!(await pushAllowed(adminPool, tenantId, userId, EVENT, { ignoreQuietHours: false }))) return;
    const tk = await adminPool.query(
      `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id=$1 AND user_id=$2 AND is_active=TRUE`,
      [tenantId, userId]
    );
    const tokens = tk.rows.map((x) => x.fcm_token);
    if (tokens.length === 0) return;
    const result = await sendToTokens({ tokens, title, body, data: { type: EVENT, deep_link: deepLink } });
    if (result.dead && result.dead.length > 0) {
      await adminPool.query(
        `UPDATE anvatrix.device_tokens SET is_active=FALSE WHERE fcm_token = ANY($1::text[])`,
        [result.dead]
      );
    }
  } catch (e) {
    logger.warn({ err: e.message }, '[movement-watcher] FCM send failed (soft)');
  }
}

// Raise an alert ATOMICALLY: [mark] does the fire-once guard write(s) — the status CAS and/or the
// movement_activity_log marker — on the SAME client/transaction as the durable notification row, so a
// notification failure ROLLS THE GUARD BACK too → the next tick retries instead of the alert being
// dropped forever (the previous code committed the marker first, in a separate txn — that gap is the
// bug this fixes). [mark] returns falsy to abort with no notification (e.g. the force-complete CAS
// matched 0 rows). FCM fires only AFTER commit. NEVER throws — a pool-connect failure returns false
// (retried next tick), so one bad alert can't abort the whole tick.
async function raiseAlert(meta, mark) {
  let client;
  try {
    client = await adminPool.connect();
  } catch (e) {
    logger.warn({ err: e.message, kind: meta.kind }, '[movement-watcher] alert: pool connect failed — retry next tick');
    return false;
  }
  const deepLink = `anvatrix://movement/${meta.requestId}`;
  let committed = false;
  try {
    await client.query('BEGIN');
    const took = await mark(client);
    if (took) {
      await client.query(
        `INSERT INTO anvatrix.notifications
           (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
         VALUES ($1,$2,$3,$4,$5,$6,$7,'HIGH')`,
        [meta.tenantId, meta.userId, EVENT, meta.title, meta.body, deepLink,
          { kind: meta.kind, movement_request_id: meta.requestId }]
      );
      await client.query('COMMIT');
      committed = true;
    } else {
      await client.query('ROLLBACK');
    }
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, kind: meta.kind }, '[movement-watcher] alert txn failed — retry next tick');
  } finally {
    client.release();
  }
  if (committed) {
    if (meta.kind === 'auto_completed') {
      realtime.emit(meta.tenantId, 'movement_live');
    }
    await pushFcm({ tenantId: meta.tenantId, userId: meta.userId, title: meta.title, body: meta.body, deepLink });
  }
  return committed;
}

async function lastTrackingTransitionOf(sessionId, db = adminPool) {
  const r = await db.query(
    `SELECT action FROM anvatrix.movement_activity_log
      WHERE movement_id=$1 AND action IN ('offline','resumed')
      ORDER BY created_at DESC, id DESC LIMIT 1`,
    [sessionId]
  );
  return r.rows[0]?.action ?? null;
}

// The fire-once marker write, on the CALLER's transaction client (so it commits atomically with the
// notification inside raiseAlert — never on its own).
function markLog(client, sessionId, requestId, tenantId, action, detail) {
  return client.query(
    `INSERT INTO anvatrix.movement_activity_log (tenant_id, request_id, movement_id, action, detail)
     VALUES ($1,$2,$3,$4,$5::jsonb)`,
    [tenantId, requestId, sessionId, action, detail ? JSON.stringify(detail) : null]
  );
}

// Distributed CAS for tracking transitions. Locking the exact session makes
// simultaneous sweeps on separate backend replicas serialize; the second one
// sees the marker committed by the first. Re-reading last_point_at under that
// lock also prevents a newly arrived fix from racing a stale outer scan.
async function markTrackingTransition(
  client,
  { sessionId, requestId, tenantId, action, detail }
) {
  const state = (await client.query(
    `SELECT COALESCE(s.last_point_at,s.started_at) AS last_at,
            COALESCE(s.last_point_at,s.started_at)
              <= now() - (GREATEST($3::int,COALESCE(ms.offline_alert_minutes,10))
                           * interval '1 minute') AS is_offline
       FROM anvatrix.movement_sessions s
       LEFT JOIN anvatrix.movement_settings ms ON ms.tenant_id=s.tenant_id
      WHERE s.id=$1 AND s.tenant_id=$2 AND s.status='active'
      FOR UPDATE OF s`,
    [sessionId, tenantId, MIN_OFFLINE_MINUTES]
  )).rows[0];
  if (!state) return false;
  if (action === 'offline' && state.is_offline !== true) return false;
  if (action === 'resumed' && state.is_offline === true) return false;

  const previous = await lastTrackingTransitionOf(sessionId, client);
  if (action === 'offline' && previous === 'offline') return false;
  if (action === 'resumed' && previous !== 'offline') return false;
  await markLog(client, sessionId, requestId, tenantId, action, detail);
  return true;
}

async function tick({ tenantId } = {}) {
  if (running) return { forceCompleted: 0, offline: 0, resumed: 0, purged: 0 };
  running = true;
  const out = { forceCompleted: 0, offline: 0, resumed: 0, purged: 0 };
  try {
    // Pre-migration deploy gate: skip cleanly until the owner runs the movement migration.
    if (tablesReady !== true) {
      tablesReady = (await adminPool.query(
        "SELECT to_regclass('anvatrix.movement_sessions') IS NOT NULL AS e"
      )).rows[0].e === true;
      if (!tablesReady) {
        if (!gateLogged) {
          gateLogged = true;
          logger.warn('[movement-watcher] movement tables not migrated yet — sweep skipped until they exist');
        }
        return out;
      }
    }

    const tp = [];
    let tclause = '';
    if (tenantId) { tp.push(tenantId); tclause = ` AND s.tenant_id = $${tp.length}`; }

    // ── 1) Parent attendance closed → force-complete (revoke by leaving 'active') ──
    const closed = await adminPool.query(
      `SELECT s.id, s.request_id, s.tenant_id, s.user_id
         FROM anvatrix.movement_sessions s
         LEFT JOIN anvatrix.attendance_records ar ON ar.id = s.attendance_record_id
        WHERE s.status = 'active'
          -- A deleted parent (muster bulk-adjust removes the row; attendance_record_id
          -- is ON DELETE SET NULL) must ALSO force-complete — the old INNER JOIN
          -- silently dropped those, orphaning the session (unstoppable, blocks new
          -- movements via ux_movement_sessions_one_active).
          -- 'absent' alone is NOT a close signal: classifyLate marks a very-late
          -- punch-in 'absent' (payroll outcome) while the row stays live/open —
          -- force-completing that employee's approved trip would re-break the
          -- start gate. Genuinely ended days are covered by punch_out_at,
          -- is_auto_closed, and the sweeper's 'missing_punch_out' close.
          AND (s.attendance_record_id IS NULL OR ar.id IS NULL
               OR ar.punch_out_at IS NOT NULL OR ar.is_auto_closed = TRUE
               OR ar.status = 'missing_punch_out')${tclause}
        LIMIT 500`,
      tp
    );
    for (const s of closed.rows) {
      // The status flip is the real fire-once guard (+ it revokes the upload token by leaving 'active').
      // Do it IN the alert txn so a notify failure rolls it back and the NEXT tick retries both — instead
      // of committing the flip, dropping the notification, and losing the alert forever (the session
      // would no longer match the 'active' closed-query, so it could never be re-alerted). The tradeoff
      // is tiny: on a rare notify failure the token stays valid ~1 extra sweep, then self-heals.
      // eslint-disable-next-line no-await-in-loop
      const fired = await raiseAlert(
        {
          tenantId: s.tenant_id, userId: s.user_id, requestId: s.request_id, kind: 'auto_completed',
          title: 'Movement auto-completed', body: 'Your field movement ended because your attendance closed.',
        },
        async (client) => {
          const upd = await client.query(
            `UPDATE anvatrix.movement_sessions
                SET status='auto_completed', ended_at=now(), end_reason='parent_attendance_closed', updated_at=now()
              WHERE id=$1 AND status='active' RETURNING id`,
            [s.id]
          );
          if (upd.rowCount === 0) return false;
          await markLog(client, s.id, s.request_id, s.tenant_id, 'auto_completed', { reason: 'parent_attendance_closed' });
          return true;
        }
      );
      if (fired) out.forceCompleted += 1;
    }

    // ── 2) Offline / resumed (staleness of the last fix vs the tenant's offline_alert_minutes) ──
    const stale = await adminPool.query(
      `SELECT s.id, s.request_id, s.tenant_id, s.user_id,
              COALESCE(s.last_point_at, s.started_at) AS last_at,
              GREATEST(${MIN_OFFLINE_MINUTES},COALESCE(ms.offline_alert_minutes,10)) AS off_min
         FROM anvatrix.movement_sessions s
         LEFT JOIN anvatrix.movement_settings ms ON ms.tenant_id = s.tenant_id
        WHERE s.status = 'active'${tclause}
        LIMIT 500`,
      tp
    );
    for (const s of stale.rows) {
      const staleMin = (Date.now() - new Date(s.last_at).getTime()) / 60000;
      // eslint-disable-next-line no-await-in-loop
      const last = await lastTrackingTransitionOf(s.id);
      if (staleMin >= Number(s.off_min) && last !== 'offline') {
        // eslint-disable-next-line no-await-in-loop
        const fired = await raiseAlert(
          {
            tenantId: s.tenant_id, userId: s.user_id, requestId: s.request_id, kind: 'gps_offline',
            title: 'Tracking went offline',
            body: 'No new location fixes were received. Check device Location and battery restrictions.',
          },
          async (client) => {
            return markTrackingTransition(client, {
              sessionId: s.id,
              requestId: s.request_id,
              tenantId: s.tenant_id,
              action: 'offline',
              detail: {
                stale_min: Math.round(staleMin),
                last_fix_at: s.last_at,
              },
            });
          }
        );
        if (fired) out.offline += 1;
      } else if (staleMin < Number(s.off_min) && last === 'offline') {
        // The point evidence is more precise than this sweeper tick. Persist it
        // so the timeline can place recovery at the actual fix/receipt time.
        // eslint-disable-next-line no-await-in-loop
        const latestFix = (await adminPool.query(
          `SELECT id::text AS point_id, recorded_at, created_at AS received_at
             FROM anvatrix.movement_points
            WHERE movement_id=$1 ORDER BY recorded_at DESC, id DESC LIMIT 1`,
          [s.id]
        )).rows[0] || null;
        // eslint-disable-next-line no-await-in-loop
        const fired = await raiseAlert(
          {
            tenantId: s.tenant_id, userId: s.user_id, requestId: s.request_id, kind: 'resumed',
            title: 'Tracking resumed', body: 'Your movement tracking is sending location again.',
          },
          async (client) => {
            return markTrackingTransition(client, {
              sessionId: s.id,
              requestId: s.request_id,
              tenantId: s.tenant_id,
              action: 'resumed',
              detail: latestFix,
            });
          }
        );
        if (fired) out.resumed += 1;
      }
    }

    // ── 3) Retention purge — raw points past the tenant's point_retention_days (default 180) ──
    const purge = await adminPool.query(
      `DELETE FROM anvatrix.movement_points p
        USING anvatrix.movement_sessions s
        WHERE p.movement_id = s.id
          AND p.recorded_at < now() - (COALESCE(
                (SELECT point_retention_days FROM anvatrix.movement_settings ms WHERE ms.tenant_id = s.tenant_id),
                180) * interval '1 day')${tclause}`,
      tp
    );
    out.purged = purge.rowCount;

    if (out.forceCompleted || out.offline || out.resumed || out.purged) {
      logger.info(out, '[movement-watcher] tick');
    }
    return out;
  } catch (e) {
    logger.error({ err: e.message }, '[movement-watcher] tick failed');
    return out;
  } finally {
    running = false;
  }
}

// Start the interval. Called ONLY from server.start() so a test require never spins a timer.
function start() {
  if (timer || !config.movementWatcher.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[movement-watcher] tick crash'));
    active.finally(() => { active = null; });
  }, config.movementWatcher.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.movementWatcher.sweepIntervalMs }, '[movement-watcher] sweeper started');
}

// Stop the interval AND await any in-flight tick so shutdown never races pool.end().
async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try { await inFlight; } catch { /* already logged */ }
  }
  running = false;
}

module.exports = { tick, start, stop };
Object.defineProperty(module.exports, '__test', {
  value: Object.freeze({
    CONTROL_HEARTBEAT_INTERVAL_SECONDS,
    MIN_OFFLINE_HEARTBEAT_INTERVALS,
    MIN_OFFLINE_MINUTES,
    lastTrackingTransitionOf,
    markTrackingTransition,
  }),
});
