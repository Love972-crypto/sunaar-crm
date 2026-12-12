'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  ANCHOR_RENEW_STREAK_CAP,
  MOBILE_CAPABILITIES,
  MOBILE_PIPELINES,
  anchorRenewAllowed,
  capabilitiesAllowPurpose,
  credentialMatchKind,
  formatMobileCredential,
  hashCredentialSecret,
  newCredentialSecret,
  parseMobileCredential,
  revokeMobileDeviceCredentials,
} = require('../src/services/mobileReliability');
const movementTest = require('../src/routes/movement').__test;
const callsTest = require('../src/routes/calls').__test;
const mobileDeviceTest = require('../src/routes/mobileDevices').__test;

describe('mobile reliability credential primitives', () => {
  it('issues a parseable opaque credential while persisting only a SHA-256 hash', () => {
    const id = '0f16776b-99ca-4a71-a0d8-d788dbb265f5';
    const issued = newCredentialSecret();
    const encoded = formatMobileCredential(id, issued.secret);
    assert.deepEqual(parseMobileCredential(encoded), { id, secret: issued.secret });
    assert.equal(issued.hash, hashCredentialSecret(issued.secret));
    assert.match(issued.hash, /^[0-9a-f]{64}$/);
    assert.equal(issued.hash.includes(issued.secret), false);
  });

  it('accepts a current secret and bounds a CONFIRMED rotation by the grace window', () => {
    const current = newCredentialSecret();
    const previous = newCredentialSecret();
    const now = new Date('2026-07-16T12:00:00.000Z');
    const row = {
      credential_hash: current.hash,
      previous_credential_hash: previous.hash,
      previous_valid_until: '2026-07-16T12:10:00.000Z',
      // The current secret has been seen on an authenticated call, so the
      // previous secret is only honored inside its window.
      credential_first_used_at: '2026-07-16T11:59:00.000Z',
    };
    assert.equal(credentialMatchKind(row, current.secret, now), 'current');
    assert.equal(credentialMatchKind(row, previous.secret, now), 'previous');
    assert.equal(
      credentialMatchKind(row, previous.secret, new Date('2026-07-16T12:10:00.001Z')),
      null
    );
    assert.equal(credentialMatchKind(row, newCredentialSecret().secret, now), null);
  });

  it('keeps the anchor secret acceptable beyond grace until the current secret is first used', () => {
    const current = newCredentialSecret();
    const previous = newCredentialSecret();
    // Far beyond the grace window — a device that lost the /renew response and
    // stayed offline must still be able to authenticate with its anchor secret.
    const afterGrace = new Date('2026-07-18T09:00:00.000Z');
    const unconfirmed = {
      credential_hash: current.hash,
      previous_credential_hash: previous.hash,
      previous_valid_until: '2026-07-16T12:10:00.000Z',
      credential_first_used_at: null,
    };
    assert.equal(credentialMatchKind(unconfirmed, previous.secret, afterGrace), 'previous');
    assert.equal(credentialMatchKind(unconfirmed, current.secret, afterGrace), 'current');
    assert.equal(credentialMatchKind(unconfirmed, newCredentialSecret().secret, afterGrace), null);
    // Once confirmed, the same presentation is rejected outside the window…
    const confirmed = { ...unconfirmed, credential_first_used_at: '2026-07-16T12:00:30.000Z' };
    assert.equal(credentialMatchKind(confirmed, previous.secret, afterGrace), null);
    // …but still honored inside it.
    assert.equal(
      credentialMatchKind(confirmed, previous.secret, new Date('2026-07-16T12:05:00.000Z')),
      'previous'
    );
    // Pre-migration DB: the column is absent from the row entirely (undefined, not null) —
    // the anchor gate must NOT fire, leaving exactly the legacy time-window behavior.
    const preMigration = { ...unconfirmed };
    delete preMigration.credential_first_used_at;
    assert.equal(credentialMatchKind(preMigration, previous.secret, afterGrace), null);
    assert.equal(
      credentialMatchKind(preMigration, previous.secret, new Date('2026-07-16T12:05:00.000Z')),
      'previous'
    );
  });

  it('caps consecutive anchor renewals; enroll pre-loads the cap until confirmation', () => {
    assert.equal(anchorRenewAllowed(0), true);
    assert.equal(anchorRenewAllowed(ANCHOR_RENEW_STREAK_CAP - 1), true);
    assert.equal(anchorRenewAllowed(ANCHOR_RENEW_STREAK_CAP), false);
    assert.equal(anchorRenewAllowed(ANCHOR_RENEW_STREAK_CAP + 5), false);
    // Pre-migration rows carry no streak column — never blocked.
    assert.equal(anchorRenewAllowed(undefined), true);
    assert.equal(anchorRenewAllowed(null), true);
  });

  it('rejects malformed ids/secrets and freezes the exact four pipeline capabilities', () => {
    assert.equal(parseMobileCredential('not-a-credential'), null);
    assert.equal(parseMobileCredential('0f16776b-99ca-4a71-a0d8-d788dbb265f5.short'), null);
    assert.deepEqual(MOBILE_CAPABILITIES, MOBILE_PIPELINES);
    assert.deepEqual([...MOBILE_PIPELINES], [
      'call_metadata',
      'recording_upload',
      'movement_collection',
      'movement_upload',
    ]);
    assert.equal(Object.isFrozen(MOBILE_PIPELINES), true);
  });

  it('requires both movement capabilities while call sync permits either call pipeline', () => {
    assert.equal(capabilitiesAllowPurpose(['call_metadata'], 'call_sync'), true);
    assert.equal(capabilitiesAllowPurpose(['recording_upload'], 'call_sync'), true);
    assert.equal(capabilitiesAllowPurpose(['movement_collection'], 'movement_tracking'), false);
    assert.equal(capabilitiesAllowPurpose(['movement_upload'], 'movement_tracking'), false);
    assert.equal(
      capabilitiesAllowPurpose(['movement_collection', 'movement_upload'], 'movement_tracking'),
      true
    );
    assert.equal(capabilitiesAllowPurpose(MOBILE_CAPABILITIES, 'unknown'), false);
  });

  it('revokes every active install and clears grace secrets in the same caller transaction', async () => {
    const writes = [];
    const db = {
      async query(sql, params) {
        if (sql.includes('to_regclass')) return { rows: [{ t: 'ready' }] };
        writes.push({ sql, params });
        return { rowCount: sql.includes('mobile_device_credentials') ? 2 : 1, rows: [] };
      },
    };
    const revoked = await revokeMobileDeviceCredentials(db, {
      tenantId: 'tenant-1',
      userId: 'user-1',
      reason: 'password_reset',
      healthStatus: 'token_expired',
    });
    assert.equal(revoked, 2);
    assert.equal(writes.length, 2);
    assert.match(writes[0].sql, /previous_credential_hash=NULL/);
    assert.match(writes[0].sql, /previous_valid_until=NULL/);
    assert.deepEqual(writes[0].params, ['tenant-1', 'user-1', 'password_reset']);
    assert.deepEqual(writes[1].params, ['tenant-1', 'user-1', 'token_expired']);
  });

  it('merges same-install capabilities without silently killing an allowed call worker', () => {
    const user = { is_crm_user: true, role: 'employee' };
    const effective = mobileDeviceTest.effectiveEnrollmentCapabilities(
      user,
      ['movement_collection', 'movement_upload'],
      ['call_metadata', 'recording_upload']
    );
    assert.deepEqual(effective, [
      'call_metadata',
      'movement_collection',
      'movement_upload',
      'recording_upload',
    ]);
    assert.equal(mobileDeviceTest.callCapabilityAllowed({ ...user, capabilities: effective }), true);
  });

  it('never preserves call capabilities after call tracking becomes unauthorized', () => {
    const user = { is_crm_user: false, role: 'employee' };
    const effective = mobileDeviceTest.effectiveEnrollmentCapabilities(
      user,
      ['movement_collection', 'movement_upload'],
      ['call_metadata', 'recording_upload']
    );
    assert.deepEqual(effective, ['movement_collection', 'movement_upload']);
    assert.equal(mobileDeviceTest.callCapabilityAllowed({ ...user, capabilities: effective }), false);
  });

  it('keeps movement-only enrollment valid without inventing call capability', () => {
    const user = { is_crm_user: false, role: 'hr' };
    const effective = mobileDeviceTest.effectiveEnrollmentCapabilities(
      user,
      ['movement_collection', 'movement_upload'],
      []
    );
    assert.deepEqual(effective, ['movement_collection', 'movement_upload']);
    assert.equal(mobileDeviceTest.callCapabilityAllowed({ ...user, capabilities: effective }), false);
  });
});

describe('movement reliability wire schemas', () => {
  it('issues a bound movement token only for an active movement-capable enrollment', async () => {
    let enrolled = true;
    const db = {
      async query(sql, params) {
        if (sql.includes('to_regclass')) return { rows: [{ t: 'mobile_device_credentials' }] };
        assert.match(sql, /capabilities @>/);
        assert.deepEqual(params, ['tenant-1', 'user-1', 'android-install-01', 7]);
        return { rowCount: enrolled ? 1 : 0, rows: enrolled ? [{ '?column?': 1 }] : [] };
      },
    };
    const auth = { tenantId: 'tenant-1', userId: 'user-1', tokenVersion: 7 };
    assert.equal(
      await movementTest.movementDeviceEnrolled(db, auth, 'android-install-01'),
      true
    );
    enrolled = false;
    assert.equal(
      await movementTest.movementDeviceEnrolled(db, auth, 'android-install-01'),
      false
    );
  });

  it('requires collector binding columns before renewing a movement token', async () => {
    assert.equal(await mobileDeviceTest.movementCollectorColumnsReady({
      query: async () => ({ rows: [{ n: 2 }] }),
    }), true);
    assert.equal(await mobileDeviceTest.movementCollectorColumnsReady({
      query: async () => ({ rows: [{ n: 1 }] }),
    }), false);
  });

  it('keeps start/reconcile optional-device and start-failed strict code contracts', () => {
    assert.equal(movementTest.movementStartSchema.safeParse({}).success, true);
    assert.equal(movementTest.movementStartSchema.safeParse({ device_install_id: 'android-install-01' }).success, true);
    assert.equal(movementTest.movementStartSchema.safeParse({ unexpected: true }).success, false);
    assert.equal(movementTest.movementStartSchema.safeParse({ device_install_id: 'short' }).success, false);
    assert.equal(movementTest.movementReconcileSchema.safeParse({}).success, true);
    assert.equal(movementTest.movementReconcileSchema.safeParse({ device_install_id: 'android-install-01' }).success, true);
    assert.equal(movementTest.movementReconcileSchema.safeParse({
      device_install_id: 'android-install-01',
      pending_session_id: '0f16776b-99ca-4a71-a0d8-d788dbb265f5',
    }).success, true);
    assert.equal(movementTest.movementReconcileSchema.safeParse({
      pending_session_id: '0f16776b-99ca-4a71-a0d8-d788dbb265f5',
    }).success, false, 'a final-drain token is always installation-bound');
    assert.equal(movementTest.movementReconcileSchema.safeParse({ unexpected: true }).success, false);
    assert.deepEqual(
      movementTest.movementStartFailedSchema.parse({ code: 'foreground_service_denied' }),
      { code: 'foreground_service_denied' }
    );
    assert.equal(movementTest.movementStartFailedSchema.safeParse({ code: 'raw text / pii' }).success, false);
  });

  it('accepts only bounded PII-free movement control health', () => {
    const parsed = movementTest.movementControlSchema.parse({
      device_install_id: 'android-install-01',
      status_code: 'gps_unavailable',
      backlog_count: 42,
      permission_state: 'foreground_only',
      provider_state: 'disabled',
      api_version: '2026-07-01',
      boot_generation: 17,
    });
    assert.equal(parsed.status_code, 'gps_unavailable');
    assert.equal(parsed.backlog_count, 42);
    assert.equal(parsed.battery_restricted, false);
    assert.equal(parsed.api_version, '2026-07-01');
    assert.equal(parsed.boot_generation, 17);
    assert.equal(
      movementTest.movementControlSchema.safeParse({ status_code: 'raw exception: phone 999' }).success,
      false
    );
  });

  it('accepts version and boot diagnostics without accepting raw errors', () => {
    const parsed = mobileDeviceTest.healthWriteSchema.parse({
      device_credential: 'x'.repeat(60),
      app_version: '1.2.3',
      api_version: '2026-07-01',
      boot_generation: 9,
      health: [{ pipeline: 'movement_collection', status_code: 'healthy' }],
    });
    assert.equal(parsed.api_version, '2026-07-01');
    assert.equal(parsed.boot_generation, 9);
    assert.equal(mobileDeviceTest.healthWriteSchema.safeParse({
      ...parsed,
      api_version: 'x'.repeat(41),
    }).success, false);
  });

  it('accepts independent movement-upload outcome and backlog health without a session contract', () => {
    const parsed = mobileDeviceTest.healthWriteSchema.parse({
      device_credential: 'x'.repeat(60),
      health: [{
        pipeline: 'movement_upload',
        status_code: 'network_unavailable',
        last_attempt_at: '2026-07-16T10:00:00.000Z',
        last_success_at: '2026-07-16T09:00:00.000Z',
        backlog_count: 37,
        oldest_pending_at: '2026-07-16T08:00:00.000Z',
      }],
    });
    assert.deepEqual(parsed.health[0], {
      pipeline: 'movement_upload',
      status_code: 'network_unavailable',
      last_attempt_at: '2026-07-16T10:00:00.000Z',
      last_success_at: '2026-07-16T09:00:00.000Z',
      backlog_count: 37,
      oldest_pending_at: '2026-07-16T08:00:00.000Z',
      battery_restricted: false,
      data_saver_blocked: false,
      background_restricted: false,
    });
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'mobileDevices.js'),
      'utf8'
    );
    const start = source.indexOf("router.post('/health'");
    const end = source.indexOf("router.get('/health'", start);
    assert.ok(start >= 0 && end > start);
    const handler = source.slice(start, end);
    assert.match(handler, /capabilities\.has\(entry\.pipeline\)/,
      'pipeline health is authorized by enrollment capability');
    assert.match(handler, /upsertPipelineHealth/);
    assert.doesNotMatch(handler, /movement_sessions/,
      'upload failure reporting remains valid before/after an active movement session');
  });

  it('keys credential heartbeats per installation credential instead of carrier IP', () => {
    const id = '0f16776b-99ca-4a71-a0d8-d788dbb265f5';
    const issued = newCredentialSecret();
    const key = mobileDeviceTest.credentialRateLimitKey({
      body: { device_credential: formatMobileCredential(id, issued.secret) },
      ip: '100.64.0.1',
    });
    assert.equal(key, `mobile-device:${id}`);
    assert.equal(
      mobileDeviceTest.credentialRateLimitKey({ body: {}, ip: '100.64.0.1' }),
      'mobile-ip:100.64.0.1'
    );
  });

  it('revokes mobile credentials at every existing tenant token-version bump site', () => {
    for (const file of ['auth.js', 'users.js', 'scim.js']) {
      const source = fs.readFileSync(path.join(__dirname, '..', 'src', 'routes', file), 'utf8');
      assert.match(source, /revokeMobileDeviceCredentials/,
        `${file} must revoke mobile credentials alongside token-version changes`);
    }
    const enrollment = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'mobileDevices.js'),
      'utf8'
    );
    assert.match(enrollment, /req\.auth\.tokenVersion[\s\S]+user\.live_token_version/,
      'a stale short access token cannot resurrect a revoked mobile credential');
    const users = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'users.js'),
      'utf8'
    );
    assert.match(users, /crmAccessRemoved[\s\S]+endSessions/,
      'true-to-false CRM access removal must be a session-ending transition');
    assert.match(users, /crm_access_removed/,
      'CRM access removal must leave an auditable refresh/device revoke reason');
    assert.match(users, /SELECT id, role, is_active, is_crm_user[\s\S]+FOR UPDATE/,
      'concurrent profile edits must serialize before deciding whether CRM access was removed');
  });

  it('keeps control heartbeat ownership on collection and batch ownership on upload', () => {
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'movement.js'),
      'utf8'
    );
    const controlStart = source.indexOf("router.post('/sessions/:id/control'");
    const pointsStart = source.indexOf("router.post('/points/batch'");
    assert.ok(controlStart >= 0 && pointsStart > controlStart);
    const control = source.slice(controlStart, pointsStart);
    assert.match(control, /pipeline: 'movement_collection'/);
    assert.doesNotMatch(control, /pipeline: 'movement_upload'/,
      'a collector heartbeat cannot rewrite upload attempt/success/backlog state');
    const points = source.slice(pointsStart);
    assert.match(points, /pipeline: 'movement_upload'/,
      'a successful batch remains the upload-health success writer');
  });

  it('keeps final-drain recovery exact-session, employee-completion-only and bounded to 24 hours', () => {
    const source = fs.readFileSync(path.join(__dirname, '..', 'src', 'routes', 'movement.js'), 'utf8');
    assert.match(source, /pending_session_id/);
    assert.match(source, /s\.id=\$1 AND s\.tenant_id=\$2 AND s\.user_id=\$3/);
    assert.match(source, /s\.status='completed'/);
    assert.match(source, /employee_completed','employee_completed_review_required/);
    assert.match(source, /s\.ended_at >= now\(\) - interval '24 hours'/);
    assert.match(source, /final_drain: true/);
    assert.match(source, /drain_expired: true/);
    assert.match(source, /collector_device_install_id IS NULL OR collector_device_install_id=\$4/,
      'bound point upload must reject a second installation');
    assert.match(source, /exists\.end_reason === 'collector_start_failed'/,
      'start-failed replay must be idempotent after a lost response');
  });
});

describe('call V2 event envelope', () => {
  it('validates events individually while the envelope preserves raw rows for acknowledgements', () => {
    const envelope = callsTest.syncV2EnvelopeSchema.parse({
      batch_id: 'batch-00000001',
      device_install_id: 'android-install-01',
      calls: [{ malformed: true }],
    });
    assert.equal(envelope.calls.length, 1);
    assert.equal(callsTest.syncV2EnvelopeSchema.safeParse({
      batch_id: 'batch-00000002',
      device_install_id: 'android-install-01',
      calls: Array.from({ length: 101 }, () => ({})),
    }).success, false, 'wire batches are capped at 100 events');
    const valid = callsTest.syncV2EventSchema.parse({
      event_id: 'v2-event-000001',
      legacy_device_call_id: 'legacy-000001',
      number: '+919999999999',
      type: 'outgoing',
      duration_seconds: 30,
      date_ms: 1784203200000,
    });
    assert.equal(valid.event_id, 'v2-event-000001');
    assert.equal(callsTest.syncV2EventSchema.safeParse({ ...valid, type: 'guessed' }).success, false);
  });
});
