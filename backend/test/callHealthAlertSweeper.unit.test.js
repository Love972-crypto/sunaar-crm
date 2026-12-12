'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const sweeper = require('../src/jobs/callHealthAlertSweeper');
const { EVENT_CATALOGUE } = require('../src/services/eventTypes');

const {
  EMPLOYEE_DEGRADED_MINUTES,
  MANAGER_DEGRADED_MINUTES,
  claimRecovered,
  dueAudiences,
  employeeIdentity,
  healthClassification,
  messageFor,
} = sweeper.__test;

const AS_OF = new Date('2026-07-16T12:00:00.000Z');
const minutesAgo = (minutes) => new Date(AS_OF.getTime() - minutes * 60 * 1000);

describe('call health alert transition policy', () => {
  it('marks only call silence at the exact 60-minute boundary as degraded', () => {
    assert.equal(healthClassification({ status_code: 'healthy', heartbeat_at: minutesAgo(59.99) }, AS_OF), 'healthy');
    assert.equal(healthClassification({ status_code: 'healthy', heartbeat_at: minutesAgo(60) }, AS_OF), 'degraded');
    assert.equal(healthClassification({ status_code: 'permission_denied', heartbeat_at: AS_OF }, AS_OF), 'degraded');
  });

  it('suppresses deliberate pause/logout instead of creating a false outage', () => {
    assert.equal(healthClassification({ status_code: 'paused', heartbeat_at: minutesAgo(200) }, AS_OF), 'suppressed');
    assert.equal(healthClassification({ status_code: 'stopped_by_user', heartbeat_at: minutesAgo(200) }, AS_OF), 'suppressed');
  });

  // Audit 26-Aug-2026 (P0-2). An office SIM that was never picked, or was removed, pauses ALL
  // collection on the device. Those states used to be reported as 'ok' -> 'healthy', so a phone
  // that had never captured one call sat outside the alert ladder indefinitely. They must
  // classify as degraded: not healthy (the outage is real) and NOT suppressed (unlike a
  // deliberate pause, this is a setup gap the agent has to be told to fix).
  it('escalates an unpicked or removed office SIM instead of hiding it', () => {
    for (const statusCode of ['office_sim_unset', 'stale_sim']) {
      assert.equal(
        healthClassification({ status_code: statusCode, heartbeat_at: AS_OF }, AS_OF),
        'degraded',
        `${statusCode} must enter the alert ladder even with a fresh heartbeat`
      );
    }
  });

  // Audit 26-Aug-2026 (A3). upsertPipelineHealth does NOT validate status_code, but
  // /v1/mobile/devices/health and /v1/movement enforce z.enum(MOBILE_STATUS_CODES). A value
  // written by /heartbeat but missing from that list therefore lands in the database while
  // being rejected everywhere it is validated. This test is what would have caught it.
  it('every /heartbeat pipeline status is a member of MOBILE_STATUS_CODES', () => {
    const { MOBILE_STATUS_CODES } = require('../src/services/mobileReliability');
    const callsSource = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'calls.js'),
      'utf8'
    );
    const mapping = callsSource.slice(
      callsSource.indexOf('const mappedStatus = {'),
      callsSource.indexOf('}[status]')
    );
    assert.ok(mapping.length > 0, 'could not locate the /heartbeat status mapping');
    const mapped = [...mapping.matchAll(/:\s*'([a-z0-9_]+)'/g)].map((m) => m[1]);
    assert.ok(mapped.length >= 6, `expected the full mapping, parsed ${mapped.length}`);
    for (const code of mapped) {
      assert.ok(
        MOBILE_STATUS_CODES.includes(code),
        `/heartbeat maps to '${code}', which is not in MOBILE_STATUS_CODES`
      );
    }
  });

  it('every heartbeat status maps to a pipeline status the sweeper understands', () => {
    // The /heartbeat route translates its status enum into mobile_pipeline_health.status_code.
    // A value that fell through to a HEALTHY_STATUSES entry would silently re-hide an outage,
    // so pin the whole mapping here rather than trusting the route in isolation.
    const callsSource = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'calls.js'),
      'utf8'
    );
    for (const status of ['office_sim_unset', 'office_sim_absent']) {
      assert.ok(
        callsSource.includes(`'${status}'`),
        `${status} must be present in HEARTBEAT_STATUSES or the client's heartbeat 400s`
      );
    }
    assert.match(callsSource, /office_sim_unset: 'office_sim_unset'/);
    assert.match(callsSource, /office_sim_absent: 'stale_sim'/);
  });

  it('keeps CRM policy removal out of employee/manager outage escalation', () => {
    const usersSource = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'users.js'),
      'utf8'
    );
    assert.match(usersSource, /crmAccessRemoved[\s\S]+healthStatus:[\s\S]+\? 'paused'/,
      'CRM removal must write the sweeper-suppressed paused policy state');
    assert.equal(
      healthClassification({ status_code: 'paused', heartbeat_at: minutesAgo(24 * 60) }, AS_OF),
      'suppressed',
    );
  });

  it('notifies employee at 2h and manager at 24h once per continuous transition', () => {
    const base = {
      alert_state: 'degraded',
      degraded_since: minutesAgo(EMPLOYEE_DEGRADED_MINUTES),
      employee_alerted_at: null,
      manager_alerted_at: null,
    };
    assert.deepEqual(dueAudiences(base, AS_OF), ['employee']);
    assert.deepEqual(dueAudiences({
      ...base,
      degraded_since: minutesAgo(MANAGER_DEGRADED_MINUTES),
    }, AS_OF), ['employee', 'manager']);
    assert.deepEqual(dueAudiences({
      ...base,
      degraded_since: minutesAgo(MANAGER_DEGRADED_MINUTES),
      employee_alerted_at: minutesAgo(1000),
      manager_alerted_at: minutesAgo(1),
    }, AS_OF), []);
  });

  it('does not schedule recovered-only or pre-threshold alerts', () => {
    assert.deepEqual(dueAudiences({ alert_state: 'healthy', degraded_since: null }, AS_OF), []);
    assert.deepEqual(dueAudiences({
      alert_state: 'degraded',
      degraded_since: minutesAgo(EMPLOYEE_DEGRADED_MINUTES - 0.01),
    }, AS_OF), []);
  });
});

describe('call health notification contract', () => {
  const employee = {
    emp_code: 'EMP1042',
    user_name: 'Riya Shah',
    branch_name: 'Pune',
  };

  it('uses complete employee identity without a hash prefix for manager copy', () => {
    assert.equal(employeeIdentity(employee), 'EMP1042 - Riya Shah - Pune');
    const degraded = messageFor('degraded', 'manager', employee);
    const recovered = messageFor('recovered', 'manager', employee);
    assert.match(degraded.body, /EMP1042 - Riya Shah - Pune/);
    assert.match(recovered.body, /EMP1042 - Riya Shah - Pune/);
    assert.doesNotMatch(degraded.body, /#/);
  });

  it('keeps employee copy actionable and both outcomes on the existing safe Calls deep link', () => {
    const degraded = messageFor('degraded', 'employee', employee);
    const recovered = messageFor('recovered', 'employee', employee);
    assert.match(degraded.body, /Open Calls/);
    assert.match(recovered.body, /healthy again/);
    assert.equal(degraded.deepLink, 'anvatrix://calls');
    assert.equal(recovered.deepLink, 'anvatrix://calls');
  });

  it('registers the background producer in the notification catalogue', () => {
    assert.deepEqual(EVENT_CATALOGUE['call.sync_health_alert'], {
      priority: 'HIGH',
      channels: ['push', 'in_app'],
      bypassesQuietHours: false,
      producer: true,
      label: 'Call sync health alert',
    });
  });

  it('uses transactional CAS timestamps; each pipeline alerts only on its own evidence', () => {
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'jobs', 'callHealthAlertSweeper.js'),
      'utf8'
    );
    // Audit 21-Aug-2026: recording_upload joins the ladder on BACKLOG AGING only. The
    // shared broken/recovered predicates must key call_metadata off status/heartbeat and
    // recording_upload off backlog_count/oldest_pending_at — never the reverse, so a dark
    // device (already alerting via call_metadata) or a busy queue cannot double-alarm.
    const broken = source.slice(
      source.indexOf('function brokenPredicate'),
      source.indexOf('function recoveredPredicate')
    );
    assert.match(broken, /pipeline='call_metadata'[\s\S]+heartbeat_at/);
    assert.match(broken, /pipeline='recording_upload'[\s\S]+backlog_count > 0/);
    assert.match(broken, /oldest_pending_at/);
    assert.doesNotMatch(
      broken.slice(broken.indexOf("pipeline='recording_upload'")),
      /heartbeat_at/
    );
    // The nudge stage keeps its own recording-backlog wake with the spaced re-arm.
    const nudgeSection = source.slice(
      source.indexOf('function recordingBacklogNudgeCandidates'),
      source.indexOf('async function claimAndNudge')
    );
    assert.match(nudgeSection, /pipeline='recording_upload'/);
    assert.match(nudgeSection, /backlog_count > 0/);
    assert.match(source, /audience === 'employee' \? 'employee_alerted_at' : 'manager_alerted_at'/);
    assert.match(source, /AND h\.\$\{timestampColumn\} IS NULL/);
    assert.match(source, /UPDATE anvatrix\.mobile_pipeline_health[\s\S]+INSERT INTO anvatrix\.notifications/);
  });

  it('emits recovered alerts from the pre-reset audience timestamps', async () => {
    const notificationInserts = [];
    const client = {
      async query(sql) {
        if (sql === 'BEGIN' || sql === 'COMMIT' || sql === 'ROLLBACK') {
          return { rows: [], rowCount: 0 };
        }
        if (/SELECT h\.employee_alerted_at, h\.manager_alerted_at/.test(sql)) {
          return {
            rows: [{
              employee_alerted_at: minutesAgo(100),
              manager_alerted_at: minutesAgo(10),
            }],
            rowCount: 1,
          };
        }
        if (/UPDATE anvatrix\.mobile_pipeline_health/.test(sql)) {
          return { rows: [], rowCount: 1 };
        }
        if (/SELECT id FROM anvatrix\.users/.test(sql) && /id=\$1/.test(sql)) {
          return { rows: [{ id: 'employee-user' }], rowCount: 1 };
        }
        if (/SELECT id FROM anvatrix\.users/.test(sql) && /role='manager'/.test(sql)) {
          return { rows: [{ id: 'manager-user' }], rowCount: 1 };
        }
        if (/INSERT INTO anvatrix\.notifications/.test(sql)) {
          notificationInserts.push(sql);
          return { rows: [], rowCount: 1 };
        }
        throw new Error(`Unexpected transaction query: ${sql}`);
      },
      release() {},
    };
    const pool = {
      async connect() { return client; },
      async query(sql) {
        if (/FROM anvatrix\.notification_preferences/.test(sql)) {
          return { rows: [], rowCount: 0 };
        }
        if (/FROM anvatrix\.device_tokens/.test(sql)) {
          return { rows: [], rowCount: 0 };
        }
        throw new Error(`Unexpected pool query: ${sql}`);
      },
    };
    const result = await claimRecovered({
      id: 'health-row',
      tenant_id: 'tenant',
      user_id: 'employee-user',
      branch_id: 'branch',
      emp_code: 'EMP1042',
      user_name: 'Riya Shah',
      branch_name: 'Pune',
    }, AS_OF, pool);

    assert.deepEqual(result, { committed: true, employeeCount: 1, managerCount: 1 });
    assert.equal(notificationInserts.length, 2);
  });
});

describe('silent sync nudge', () => {
  const { nudgeCandidates, claimAndNudge } = sweeper.__test;
  const row = { id: 'health-row', tenant_id: 'tenant', user_id: 'employee-user' };

  it('selects only quiet, unsuppressed, re-armed rows (episode = nudged_at vs heartbeat)', async () => {
    let captured = null;
    const pool = {
      async query(sql, params) {
        captured = { sql, params };
        return { rows: [row], rowCount: 1 };
      },
    };
    const rows = await nudgeCandidates(AS_OF, { tenantId: 'tenant', pool });
    assert.deepEqual(rows, [row]);
    assert.match(captured.sql, /h\.pipeline='call_metadata'/);
    assert.match(captured.sql, /u\.is_active/);
    assert.match(captured.sql, /h\.status_code <> ALL\(\$4::text\[\]\)/, 'paused/logged-out never nudged');
    assert.match(
      captured.sql,
      /h\.nudged_at IS NULL OR h\.nudged_at <= h\.heartbeat_at/,
      'a fresh heartbeat past the last nudge re-arms the episode'
    );
    assert.match(
      captured.sql,
      /EXISTS \(SELECT 1 FROM anvatrix\.device_tokens t[\s\S]+t\.platform='android'/,
      'token-less rows must never pin the ORDER BY head and starve the batch'
    );
    assert.equal(captured.params[0], AS_OF);
    assert.equal(captured.params[4], 'tenant');
  });

  it('targets only android tokens and stamps the claim with the DATABASE clock', async () => {
    const queries = [];
    const pool = {
      async query(sql) {
        queries.push(sql);
        if (/FROM anvatrix\.device_tokens/.test(sql)) {
          assert.match(sql, /platform='android'/, 'web/iOS tokens would break the silent contract');
          return { rows: [{ fcm_token: 'tok-1' }], rowCount: 1 };
        }
        if (/SET nudged_at/.test(sql)) {
          assert.match(sql, /SET nudged_at=now\(\)/,
            'nudged_at must use the DB clock — heartbeat_at is DB-clock too, mixing clocks can wedge re-arm');
          return { rows: [{ id: row.id }], rowCount: 1 };
        }
        throw new Error(`Unexpected query: ${sql}`);
      },
    };
    await claimAndNudge(row, AS_OF, pool);
    assert.equal(queries.length >= 2, true);
  });

  it('skips WITHOUT marking when the user has no active push token', async () => {
    const queries = [];
    const pool = {
      async query(sql) {
        queries.push(sql);
        if (/FROM anvatrix\.device_tokens/.test(sql)) return { rows: [], rowCount: 0 };
        throw new Error(`Unexpected query: ${sql}`);
      },
    };
    assert.equal(await claimAndNudge(row, AS_OF, pool), false);
    assert.equal(queries.some((sql) => /SET nudged_at/.test(sql)), false,
      'an un-tokened device must stay eligible for when a token registers');
  });

  it('marks BEFORE sending so a crashed/failed transport cannot burn the FCM budget twice', async () => {
    const queries = [];
    const pool = {
      async query(sql) {
        queries.push(sql);
        if (/FROM anvatrix\.device_tokens/.test(sql)) {
          return { rows: [{ fcm_token: 'tok-1' }], rowCount: 1 };
        }
        if (/SET nudged_at/.test(sql)) {
          assert.match(sql, /nudged_at IS NULL OR nudged_at <= heartbeat_at/, 'CAS guards the claim');
          return { rows: [{ id: row.id }], rowCount: 1 };
        }
        throw new Error(`Unexpected query: ${sql}`);
      },
    };
    // Firebase is unconfigured under test → sendDataToTokens throws → soft-caught.
    // The claim must already be durable at that point (mark-before-send).
    assert.equal(await claimAndNudge(row, AS_OF, pool), false);
    assert.equal(queries.some((sql) => /SET nudged_at/.test(sql)), true);
  });

  it('loses the CAS silently when another sweep already claimed the episode', async () => {
    const pool = {
      async query(sql) {
        if (/FROM anvatrix\.device_tokens/.test(sql)) {
          return { rows: [{ fcm_token: 'tok-1' }], rowCount: 1 };
        }
        if (/SET nudged_at/.test(sql)) return { rows: [], rowCount: 0 };
        throw new Error(`Unexpected query: ${sql}`);
      },
    };
    assert.equal(await claimAndNudge(row, AS_OF, pool), false);
  });
});
