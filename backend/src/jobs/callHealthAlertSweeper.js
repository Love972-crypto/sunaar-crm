'use strict';

// Call health transition watcher. The native client reports four independent
// pipelines; two drive availability alerts, each on its OWN evidence so neither
// can duplicate or mislabel the other (audit 21-Aug-2026):
//   call_metadata    — unhealthy status OR 60m heartbeat silence
//   recording_upload — self-reported backlog whose oldest item aged past
//                      RECORDING_BACKLOG_ALERT_HOURS (never status/silence: a
//                      dark device already alerts through call_metadata)
//
// Lifecycle (per pipeline row):
//   healthy --(pipeline's broken predicate)----> degraded
//   degraded --(pipeline's recovered predicate)-> healthy
//
// A continuous degraded stretch notifies the employee once at two hours and
// active managers in the employee's current branch once at 24 hours. Recovery
// is emitted once only to each audience that received the degraded alert.
// Durable notification rows and each fire-once timestamp share one transaction;
// FCM is post-commit best effort.

const { adminPool } = require('../db');
const { sendToTokens, sendDataToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');

const EVENT = 'call.sync_health_alert';
const PIPELINE = 'call_metadata';
const ALERT_PIPELINES = Object.freeze(['call_metadata', 'recording_upload']);
const EMPLOYEE_DEGRADED_MINUTES = 2 * 60;
const MANAGER_DEGRADED_MINUTES = 24 * 60;
const STALE_MINUTES = 60;
// Audit 21-Aug-2026: recording_upload joins the ladder on BACKLOG AGING only — a device
// whose oldest self-reported pending recording is older than this while metadata stays
// healthy was previously invisible to every alert forever.
const RECORDING_BACKLOG_ALERT_HOURS = 6;
const HEALTHY_STATUSES = Object.freeze(['healthy', 'idle', 'running']);
const SUPPRESSED_STATUSES = Object.freeze(['paused', 'stopped_by_user']);

// Per-pipeline "is (still) broken" predicate. call_metadata breaks on unhealthy status or
// heartbeat silence; recording_upload breaks ONLY on an aged self-reported backlog, so a
// dark device (whose call_metadata row already alerts) or a merely-busy queue can never
// double-alarm. `asOf`/`healthy` are the $-placeholders of the enclosing query; `alias`
// is the row alias prefix (e.g. 'h.').
function brokenPredicate(asOf, healthy, alias = 'h.') {
  return `(
        (${alias}pipeline='call_metadata'
          AND (${alias}status_code <> ALL(${healthy}::text[])
               OR ${alias}heartbeat_at <= ${asOf}::timestamptz - interval '60 minutes'))
        OR (${alias}pipeline='recording_upload'
          AND ${alias}backlog_count > 0
          AND ${alias}oldest_pending_at IS NOT NULL
          AND ${alias}oldest_pending_at <= ${asOf}::timestamptz - interval '${RECORDING_BACKLOG_ALERT_HOURS} hours')
      )`;
}

function recoveredPredicate(asOf, healthy, alias = 'h.') {
  return `(
        (${alias}pipeline='call_metadata'
          AND ${alias}status_code=ANY(${healthy}::text[])
          AND ${alias}heartbeat_at > ${asOf}::timestamptz - interval '60 minutes')
        OR (${alias}pipeline='recording_upload'
          AND (${alias}backlog_count = 0 OR ${alias}oldest_pending_at IS NULL
               OR ${alias}oldest_pending_at > ${asOf}::timestamptz - interval '${RECORDING_BACKLOG_ALERT_HOURS} hours'))
      )`;
}

let timer = null;
let running = false;
let active = null;
let columnsReady = null;
let nudgeColumnReady = null;
let gateLogged = false;

const emptyResult = () => ({
  degradedTransitions: 0,
  suppressedTransitions: 0,
  employeeDegraded: 0,
  managerDegraded: 0,
  employeeRecovered: 0,
  managerRecovered: 0,
  nudgesSent: 0,
});

function asMillis(value) {
  const millis = value instanceof Date ? value.getTime() : new Date(value).getTime();
  return Number.isFinite(millis) ? millis : 0;
}

function healthClassification(row, asOf = new Date()) {
  if (SUPPRESSED_STATUSES.includes(row?.status_code)) return 'suppressed';
  const unhealthy = !HEALTHY_STATUSES.includes(row?.status_code);
  const stale = asMillis(asOf) - asMillis(row?.heartbeat_at) >= STALE_MINUTES * 60 * 1000;
  return unhealthy || stale ? 'degraded' : 'healthy';
}

function dueAudiences(row, asOf = new Date()) {
  if (row?.alert_state !== 'degraded' || !row?.degraded_since) return [];
  const degradedMinutes = (asMillis(asOf) - asMillis(row.degraded_since)) / 60000;
  const due = [];
  if (!row.employee_alerted_at && degradedMinutes >= EMPLOYEE_DEGRADED_MINUTES) {
    due.push('employee');
  }
  if (!row.manager_alerted_at && degradedMinutes >= MANAGER_DEGRADED_MINUTES) {
    due.push('manager');
  }
  return due;
}

function employeeIdentity(row) {
  const code = String(row?.emp_code || '').trim() || 'Emp code unavailable';
  const name = String(row?.user_name || '').trim() || 'Employee';
  const branch = String(row?.branch_name || '').trim() || 'No branch';
  return `${code} - ${name} - ${branch}`;
}

function messageFor(kind, audience, row) {
  const recording = row?.pipeline === 'recording_upload';
  if (kind === 'degraded' && audience === 'employee') {
    return {
      title: recording ? 'Call recordings are stuck' : 'Call sync needs attention',
      body: recording
        ? 'Call recordings on your phone have not uploaded for hours. Open Calls, connect to Wi-Fi or charge the phone, and keep the app open for a minute.'
        : 'Call metadata sync has remained unavailable for 2 hours. Open Calls and follow the recovery steps.',
      deepLink: 'anvatrix://calls',
    };
  }
  if (kind === 'degraded') {
    return {
      title: recording ? 'Call recordings not uploading' : 'Call sync unavailable',
      body: recording
        ? `${employeeIdentity(row)} has recordings stuck on the phone for over a day. Open Sync Health to review.`
        : `${employeeIdentity(row)} has had unavailable call metadata sync for 24 hours. Open Sync Health to review.`,
      deepLink: 'anvatrix://calls',
    };
  }
  if (audience === 'employee') {
    return {
      title: recording ? 'Call recordings uploading again' : 'Call sync recovered',
      body: recording
        ? 'Your phone’s pending call recordings are uploading again.'
        : 'Your phone is communicating and call metadata sync is healthy again.',
      deepLink: 'anvatrix://calls',
    };
  }
  return {
    title: recording ? 'Call recordings recovered' : 'Call sync recovered',
    body: recording
      ? `${employeeIdentity(row)}’s pending call recordings are uploading again.`
      : `${employeeIdentity(row)} is communicating and call metadata sync is healthy again.`,
    deepLink: 'anvatrix://calls',
  };
}

async function reliabilityColumnsReady(pool = adminPool) {
  if (columnsReady === true) return true;
  const ready = (await pool.query(
    `SELECT to_regclass('anvatrix.mobile_pipeline_health') IS NOT NULL
            AND (SELECT count(*)::int
                   FROM information_schema.columns
                  WHERE table_schema='anvatrix'
                    AND table_name='mobile_pipeline_health'
                    AND column_name=ANY($1::text[]))=$2 AS ready`,
    [['alert_state', 'degraded_since', 'employee_alerted_at', 'manager_alerted_at'], 4]
  )).rows[0]?.ready === true;
  if (ready) columnsReady = true;
  return ready;
}

// nudged_at ships later than the alert columns; probe separately so an
// un-migrated DB silently skips only the nudge step, never the alerts.
async function nudgeColumnsReady(pool = adminPool) {
  if (nudgeColumnReady === true) return true;
  const ready = (await pool.query(
    `SELECT count(*)::int=1 AS ready
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='mobile_pipeline_health'
        AND column_name='nudged_at'`
  )).rows[0]?.ready === true;
  if (ready) nudgeColumnReady = true;
  return ready;
}

function tenantSql(tenantId, params, alias = 'h') {
  if (!tenantId) return '';
  params.push(tenantId);
  return ` AND ${alias}.tenant_id=$${params.length}`;
}

async function markDegraded(asOf, { tenantId, pool = adminPool } = {}) {
  const params = [asOf, config.callHealthAlerts.batchLimit, SUPPRESSED_STATUSES, HEALTHY_STATUSES];
  const tenantClause = tenantSql(tenantId, params);
  const result = await pool.query(
    `WITH candidates AS (
       SELECT h.id
         FROM anvatrix.mobile_pipeline_health h
        WHERE h.pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
          AND h.alert_state='healthy'
          AND h.status_code <> ALL($3::text[])
          AND ${brokenPredicate('$1', '$4')}${tenantClause}
        ORDER BY h.heartbeat_at, h.id
        FOR UPDATE SKIP LOCKED
        LIMIT $2
     )
     UPDATE anvatrix.mobile_pipeline_health h
        SET alert_state='degraded',
            degraded_since=LEAST(h.heartbeat_at,$1),
            employee_alerted_at=NULL,
            manager_alerted_at=NULL,
            updated_at=now()
       FROM candidates c
      WHERE h.id=c.id
      RETURNING h.id`,
    params
  );
  return result.rowCount;
}

async function resetSuppressed({ tenantId, pool = adminPool } = {}) {
  const params = [config.callHealthAlerts.batchLimit, SUPPRESSED_STATUSES];
  const tenantClause = tenantSql(tenantId, params);
  const result = await pool.query(
    `WITH candidates AS (
       SELECT h.id
         FROM anvatrix.mobile_pipeline_health h
        WHERE h.pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
          AND h.alert_state='degraded'
          AND h.status_code=ANY($2::text[])${tenantClause}
        ORDER BY h.updated_at, h.id
        FOR UPDATE SKIP LOCKED
        LIMIT $1
     )
     UPDATE anvatrix.mobile_pipeline_health h
        SET alert_state='healthy', degraded_since=NULL,
            employee_alerted_at=NULL, manager_alerted_at=NULL, updated_at=now()
       FROM candidates c
      WHERE h.id=c.id
      RETURNING h.id`,
    params
  );
  return result.rowCount;
}

async function candidates(kind, asOf, { tenantId, pool = adminPool } = {}) {
  const params = [asOf, config.callHealthAlerts.batchLimit];
  let predicate;
  if (kind === 'recovered') {
    params.push(HEALTHY_STATUSES);
    predicate = `h.alert_state='degraded'
      AND ${recoveredPredicate('$1', '$3')}`;
  } else {
    const threshold = kind === 'employee' ? EMPLOYEE_DEGRADED_MINUTES : MANAGER_DEGRADED_MINUTES;
    const column = kind === 'employee' ? 'employee_alerted_at' : 'manager_alerted_at';
    params.push(threshold, SUPPRESSED_STATUSES, HEALTHY_STATUSES);
    predicate = `h.alert_state='degraded' AND h.${column} IS NULL
      AND h.degraded_since <= $1::timestamptz - ($3::int * interval '1 minute')
      AND h.status_code <> ALL($4::text[])
      AND ${brokenPredicate('$1', '$5')}`;
  }
  const tenantClause = tenantSql(tenantId, params);
  const { rows } = await pool.query(
    `SELECT h.id, h.tenant_id, h.user_id, h.device_install_id, h.pipeline, h.status_code,
            h.heartbeat_at, h.alert_state, h.degraded_since,
            h.employee_alerted_at, h.manager_alerted_at,
            u.name AS user_name, u.emp_code, u.branch_id, b.name AS branch_name
       FROM anvatrix.mobile_pipeline_health h
       JOIN anvatrix.users u ON u.id=h.user_id AND u.tenant_id=h.tenant_id
       LEFT JOIN anvatrix.branches b ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
      WHERE h.pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
        AND u.is_active AND ${predicate}${tenantClause}
      ORDER BY h.degraded_since, h.id
      LIMIT $2`,
    params
  );
  return rows;
}

async function recipientsFor(client, row, audience) {
  if (audience === 'employee') {
    const { rows } = await client.query(
      `SELECT id FROM anvatrix.users
        WHERE id=$1 AND tenant_id=$2 AND is_active
        LIMIT 1`,
      [row.user_id, row.tenant_id]
    );
    return rows.map((item) => item.id);
  }
  if (!row.branch_id) return [];
  const { rows } = await client.query(
    `SELECT id FROM anvatrix.users
      WHERE tenant_id=$1 AND branch_id=$2 AND role='manager' AND is_active
      ORDER BY id`,
    [row.tenant_id, row.branch_id]
  );
  return rows.map((item) => item.id);
}

async function insertNotifications(client, row, recipients, kind, audience) {
  if (recipients.length === 0) return [];
  const message = messageFor(kind, audience, row);
  const payload = {
    kind,
    audience,
    pipeline: row.pipeline || PIPELINE,
    employee_user_id: row.user_id,
    reason_code: kind === 'degraded'
      ? (row.pipeline === 'recording_upload' ? 'recording_backlog' : row.status_code)
      : null,
  };
  await client.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id,user_id,event_type,title,body,deep_link,payload,priority)
     SELECT $1,recipient_id,$2,$3,$4,$5,$6::jsonb,'HIGH'
       FROM unnest($7::uuid[]) AS recipient_id`,
    [row.tenant_id, EVENT, message.title, message.body, message.deepLink,
      JSON.stringify(payload), recipients]
  );
  return recipients.map((userId) => ({
    tenantId: row.tenant_id,
    userId,
    title: message.title,
    body: message.body,
    deepLink: message.deepLink,
  }));
}

async function pushFcm(item, pool = adminPool) {
  try {
    if (!(await pushAllowed(pool, item.tenantId, item.userId, EVENT, { ignoreQuietHours: false }))) {
      return;
    }
    const tokens = (await pool.query(
      `SELECT fcm_token FROM anvatrix.device_tokens
        WHERE tenant_id=$1 AND user_id=$2 AND is_active=TRUE`,
      [item.tenantId, item.userId]
    )).rows.map((row) => row.fcm_token);
    if (tokens.length === 0) return;
    const result = await sendToTokens({
      tokens,
      title: item.title,
      body: item.body,
      data: { type: EVENT, deep_link: item.deepLink },
    });
    if (result.dead?.length) {
      await pool.query(
        `UPDATE anvatrix.device_tokens SET is_active=FALSE
          WHERE fcm_token=ANY($1::text[])`,
        [result.dead]
      );
    }
  } catch (error) {
    logger.warn({ err: error.message }, '[call-health-alert] FCM send failed (soft)');
  }
}

// Silent wake for a quiet device: one data-only FCM per silence episode, sent BEFORE the
// device would turn degraded/alerted, so a merely-dozing phone syncs instead of alarming
// anyone. Deliberately writes NO notifications row and takes NO pushAllowed gate — this is
// transport plumbing that wakes the native worker, not a user-facing message. Re-arms
// automatically: any fresh heartbeat moves heartbeat_at past nudged_at.
async function nudgeCandidates(asOf, { tenantId, pool = adminPool } = {}) {
  const params = [asOf, config.callHealthAlerts.nudgeAfterMinutes,
    config.callHealthAlerts.batchLimit, SUPPRESSED_STATUSES];
  const tenantClause = tenantSql(tenantId, params);
  // The android-token EXISTS is load-bearing: without it, token-less rows (uninstalled
  // apps whose tokens this feature itself deactivates) pin the head of the ORDER BY
  // heartbeat_at window forever and starve the whole batch as the fleet ages.
  const { rows } = await pool.query(
    `SELECT h.id, h.tenant_id, h.user_id
       FROM anvatrix.mobile_pipeline_health h
       JOIN anvatrix.users u ON u.id=h.user_id AND u.tenant_id=h.tenant_id
      WHERE h.pipeline='call_metadata'
        AND u.is_active
        AND h.status_code <> ALL($4::text[])
        AND h.heartbeat_at <= $1::timestamptz - ($2::int * interval '1 minute')
        AND (h.nudged_at IS NULL OR h.nudged_at <= h.heartbeat_at)
        AND EXISTS (SELECT 1 FROM anvatrix.device_tokens t
                     WHERE t.tenant_id=h.tenant_id AND t.user_id=h.user_id
                       AND t.is_active=TRUE AND t.platform='android')${tenantClause}
      ORDER BY h.heartbeat_at, h.id
      LIMIT $3`,
    params
  );
  return rows;
}

// Recording-backlog nudge (audit 21-Aug-2026): a device whose call_metadata heartbeats
// stay perfectly healthy while its recording_upload queue ages was invisible to every
// stage above — the metadata nudge keys off heartbeat SILENCE, and recording_upload is
// excluded from the alert ladder by design. backlog_count/oldest_pending_at are the
// device's own truthful self-report (CallMobileHealthReporter); when the oldest pending
// recording is older than the nudge window, wake the device with the same silent FCM so
// its expedited capture+drain runs now instead of waiting out Doze or a parked queue.
async function recordingBacklogNudgeCandidates(asOf, { tenantId, pool = adminPool } = {}) {
  const params = [asOf, config.callHealthAlerts.nudgeAfterMinutes,
    config.callHealthAlerts.batchLimit, SUPPRESSED_STATUSES];
  const tenantClause = tenantSql(tenantId, params);
  const { rows } = await pool.query(
    `SELECT h.id, h.tenant_id, h.user_id
       FROM anvatrix.mobile_pipeline_health h
       JOIN anvatrix.users u ON u.id=h.user_id AND u.tenant_id=h.tenant_id
      WHERE h.pipeline='recording_upload'
        AND u.is_active
        AND h.status_code <> ALL($4::text[])
        AND h.backlog_count > 0
        AND h.oldest_pending_at IS NOT NULL
        AND h.oldest_pending_at <= $1::timestamptz - ($2::int * interval '1 minute')
        AND (h.nudged_at IS NULL OR h.nudged_at <= $1::timestamptz - ($2::int * interval '1 minute'))
        AND EXISTS (SELECT 1 FROM anvatrix.device_tokens t
                     WHERE t.tenant_id=h.tenant_id AND t.user_id=h.user_id
                       AND t.is_active=TRUE AND t.platform='android')${tenantClause}
      ORDER BY h.oldest_pending_at, h.id
      LIMIT $3`,
    params
  );
  return rows;
}

async function claimAndNudge(row, asOf, pool = adminPool, { rearm = 'heartbeat' } = {}) {
  // ANDROID tokens only: the nudge is meaningless off-Android, and the shipped web
  // service worker renders any background message as a visible notification — sending
  // there would break the silent contract (and bypass quiet hours). A device with no
  // token stays eligible (skip WITHOUT marking) for when one registers.
  const tokens = (await pool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens
      WHERE tenant_id=$1 AND user_id=$2 AND is_active=TRUE AND platform='android'`,
    [row.tenant_id, row.user_id]
  )).rows.map((item) => item.fcm_token);
  if (tokens.length === 0) return false;
  // Mark-before-send: the fire-once CAS protects the high-priority FCM budget even
  // if the process dies mid-send; the next heartbeat re-arms the episode. nudged_at
  // is stamped with the DATABASE clock — heartbeat_at is also written by Postgres
  // now(), so the re-arm comparison never mixes two machines' clocks.
  // The 'backlog' re-arm spaces repeats by nudgeAfterMinutes instead: a backlog row's
  // heartbeat_at refreshes every minute, so the heartbeat CAS would nudge every tick.
  const rearmPredicate = rearm === 'backlog'
    ? `(nudged_at IS NULL OR nudged_at <= $2::timestamptz - ($3::int * interval '1 minute'))`
    : `(nudged_at IS NULL OR nudged_at <= heartbeat_at)`;
  const claimParams = rearm === 'backlog'
    ? [row.id, asOf, config.callHealthAlerts.nudgeAfterMinutes]
    : [row.id];
  const claim = await pool.query(
    `UPDATE anvatrix.mobile_pipeline_health
        SET nudged_at=now(), updated_at=now()
      WHERE id=$1 AND ${rearmPredicate}
    RETURNING id`,
    claimParams
  );
  if (claim.rowCount === 0) return false;
  try {
    const result = await sendDataToTokens({
      tokens,
      data: { type: 'call_sync_nudge' },
      ttlSeconds: config.callHealthAlerts.nudgeTtlSeconds,
    });
    if (result.dead?.length) {
      await pool.query(
        `UPDATE anvatrix.device_tokens SET is_active=FALSE
          WHERE fcm_token=ANY($1::text[])`,
        [result.dead]
      );
    }
    return result.success > 0;
  } catch (error) {
    logger.warn({ err: error.message }, '[call-health-alert] nudge send failed (soft)');
    return false;
  }
}

async function claimDegraded(row, audience, asOf, pool = adminPool) {
  const client = await pool.connect();
  const timestampColumn = audience === 'employee' ? 'employee_alerted_at' : 'manager_alerted_at';
  const threshold = audience === 'employee' ? EMPLOYEE_DEGRADED_MINUTES : MANAGER_DEGRADED_MINUTES;
  let pushes = [];
  let committed = false;
  try {
    await client.query('BEGIN');
    const recipients = await recipientsFor(client, row, audience);
    if (recipients.length === 0) {
      await client.query('ROLLBACK');
      return false;
    }
    const claim = await client.query(
      `UPDATE anvatrix.mobile_pipeline_health h
          SET ${timestampColumn}=$2, updated_at=now()
        WHERE h.id=$1
          AND h.pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
          AND h.alert_state='degraded'
          AND h.${timestampColumn} IS NULL
          AND h.degraded_since <= $2::timestamptz - ($3::int * interval '1 minute')
          AND h.status_code <> ALL($4::text[])
          AND ${brokenPredicate('$2', '$5')}
      RETURNING h.id`,
      [row.id, asOf, threshold, SUPPRESSED_STATUSES, HEALTHY_STATUSES]
    );
    if (claim.rowCount === 0) {
      await client.query('ROLLBACK');
      return false;
    }
    pushes = await insertNotifications(client, row, recipients, 'degraded', audience);
    await client.query('COMMIT');
    committed = true;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: error.message, audience }, '[call-health-alert] degraded alert failed');
  } finally {
    client.release();
  }
  if (committed) {
    for (const push of pushes) {
      // eslint-disable-next-line no-await-in-loop
      await pushFcm(push, pool);
    }
  }
  return committed;
}

async function claimRecovered(row, asOf, pool = adminPool) {
  const client = await pool.connect();
  let pushes = [];
  let employeeCount = 0;
  let managerCount = 0;
  let committed = false;
  try {
    await client.query('BEGIN');
    // Capture the old fire-once timestamps before clearing them. PostgreSQL
    // RETURNING observes the post-UPDATE values, so returning these columns from
    // the reset itself would always suppress the matching recovery alerts.
    const claimed = (await client.query(
      `SELECT h.employee_alerted_at, h.manager_alerted_at
         FROM anvatrix.mobile_pipeline_health h
        WHERE h.id=$1
          AND h.pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
          AND h.alert_state='degraded'
          AND ${recoveredPredicate('$2', '$3')}
        FOR UPDATE`,
      [row.id, asOf, HEALTHY_STATUSES]
    )).rows[0];
    if (!claimed) {
      await client.query('ROLLBACK');
      return { committed: false, employeeCount, managerCount };
    }
    const reset = await client.query(
      `UPDATE anvatrix.mobile_pipeline_health
          SET alert_state='healthy', degraded_since=NULL,
              employee_alerted_at=NULL, manager_alerted_at=NULL, updated_at=now()
        WHERE id=$1
          AND pipeline=ANY('{${ALERT_PIPELINES.join(',')}}'::text[])
          AND alert_state='degraded'`,
      [row.id]
    );
    if (reset.rowCount === 0) {
      await client.query('ROLLBACK');
      return { committed: false, employeeCount, managerCount };
    }
    if (claimed.employee_alerted_at) {
      const recipients = await recipientsFor(client, row, 'employee');
      pushes.push(...await insertNotifications(client, row, recipients, 'recovered', 'employee'));
      employeeCount = recipients.length > 0 ? 1 : 0;
    }
    if (claimed.manager_alerted_at) {
      const recipients = await recipientsFor(client, row, 'manager');
      pushes.push(...await insertNotifications(client, row, recipients, 'recovered', 'manager'));
      managerCount = recipients.length > 0 ? 1 : 0;
    }
    await client.query('COMMIT');
    committed = true;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: error.message }, '[call-health-alert] recovery alert failed');
  } finally {
    client.release();
  }
  if (committed) {
    for (const push of pushes) {
      // eslint-disable-next-line no-await-in-loop
      await pushFcm(push, pool);
    }
  }
  return { committed, employeeCount, managerCount };
}

async function tick({ tenantId, asOf = new Date(), pool = adminPool } = {}) {
  if (running) return emptyResult();
  running = true;
  const out = emptyResult();
  try {
    if (!(await reliabilityColumnsReady(pool))) {
      if (!gateLogged) {
        gateLogged = true;
        logger.warn('[call-health-alert] reliability alert columns not migrated; sweep skipped');
      }
      return out;
    }

    out.degradedTransitions = await markDegraded(asOf, { tenantId, pool });
    out.suppressedTransitions = await resetSuppressed({ tenantId, pool });

    if (config.callHealthAlerts.nudgeEnabled && await nudgeColumnsReady(pool)) {
      const sleepy = await nudgeCandidates(asOf, { tenantId, pool });
      for (const row of sleepy) {
        // eslint-disable-next-line no-await-in-loop
        if (await claimAndNudge(row, asOf, pool)) out.nudgesSent += 1;
      }
      const backlogged = await recordingBacklogNudgeCandidates(asOf, { tenantId, pool });
      for (const row of backlogged) {
        // eslint-disable-next-line no-await-in-loop
        if (await claimAndNudge(row, asOf, pool, { rearm: 'backlog' })) out.nudgesSent += 1;
      }
    }

    const recovered = await candidates('recovered', asOf, { tenantId, pool });
    for (const row of recovered) {
      // eslint-disable-next-line no-await-in-loop
      const result = await claimRecovered(row, asOf, pool);
      out.employeeRecovered += result.employeeCount;
      out.managerRecovered += result.managerCount;
    }

    for (const audience of ['employee', 'manager']) {
      // eslint-disable-next-line no-await-in-loop
      const due = await candidates(audience, asOf, { tenantId, pool });
      for (const row of due) {
        // eslint-disable-next-line no-await-in-loop
        const sent = await claimDegraded(row, audience, asOf, pool);
        if (sent) {
          if (audience === 'employee') out.employeeDegraded += 1;
          else out.managerDegraded += 1;
        }
      }
    }

    if (Object.values(out).some((value) => value > 0)) {
      logger.info(out, '[call-health-alert] tick');
    }
    return out;
  } catch (error) {
    logger.error({ err: error.message }, '[call-health-alert] tick failed');
    return out;
  } finally {
    running = false;
  }
}

function start() {
  if (timer || !config.callHealthAlerts.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((error) => logger.error({ err: error.message }, '[call-health-alert] tick crash'));
    active.finally(() => { active = null; });
  }, config.callHealthAlerts.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.callHealthAlerts.sweepIntervalMs }, '[call-health-alert] sweeper started');
}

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

Object.defineProperty(module.exports, '__test', {
  value: Object.freeze({
    EMPLOYEE_DEGRADED_MINUTES,
    EVENT,
    HEALTHY_STATUSES,
    MANAGER_DEGRADED_MINUTES,
    STALE_MINUTES,
    SUPPRESSED_STATUSES,
    dueAudiences,
    employeeIdentity,
    healthClassification,
    messageFor,
    claimRecovered,
    nudgeCandidates,
    claimAndNudge,
  }),
});

module.exports.tick = tick;
module.exports.start = start;
module.exports.stop = stop;
