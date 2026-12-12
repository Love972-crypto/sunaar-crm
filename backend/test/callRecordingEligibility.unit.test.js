'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const callsRouter = require('../src/routes/calls');

const { recordingWriteEligibility } = callsRouter.__test;

function request(overrides = {}) {
  return {
    auth: {
      tenantId: '11111111-1111-4111-8111-111111111111',
      userId: '22222222-2222-4222-8222-222222222222',
      tokenVersion: 7,
      isDeviceSync: false,
      deviceInstallId: null,
      ...overrides,
    },
  };
}

function dbWith(user, credentialRows = []) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      if (sql.includes('FROM anvatrix.users')) return { rows: user ? [user] : [] };
      if (sql.includes('FROM anvatrix.mobile_device_credentials')) {
        return { rows: credentialRows };
      }
      throw new Error(`unexpected query: ${sql}`);
    },
  };
}

describe('recording write live eligibility', () => {
  it('fails closed when current CRM access is absent or the token version is stale', async () => {
    const disabled = await recordingWriteEligibility(
      dbWith({ is_active: true, is_crm_user: false, token_version: 7 }),
      request(),
    );
    assert.deepEqual(disabled, {
      allowed: false,
      status: 403,
      error: 'crm_call_tracking_disabled',
    });

    const stale = await recordingWriteEligibility(
      dbWith({ is_active: true, is_crm_user: true, token_version: 8 }),
      request(),
    );
    assert.deepEqual(stale, {
      allowed: false,
      status: 403,
      error: 'crm_call_tracking_disabled',
    });
  });

  it('requires recording_upload on an installation-bound call token', async () => {
    const db = dbWith(
      { is_active: true, is_crm_user: true, token_version: 7 },
      [],
    );
    const denied = await recordingWriteEligibility(
      db,
      request({ isDeviceSync: true, deviceInstallId: 'android-install-123' }),
    );
    assert.deepEqual(denied, {
      allowed: false,
      status: 403,
      error: 'recording_upload_not_allowed',
    });
    assert.match(db.calls[0].sql, /FOR SHARE/);
    assert.match(db.calls[1].sql, /'recording_upload'=ANY\(capabilities\)/);
    assert.match(db.calls[1].sql, /FOR SHARE/);
  });

  it('allows an eligible foreground session and a current recording-capable installation', async () => {
    const user = { is_active: true, is_crm_user: true, token_version: 7 };
    const foregroundDb = dbWith(user);
    assert.deepEqual(
      await recordingWriteEligibility(foregroundDb, request()),
      { allowed: true },
    );
    assert.equal(foregroundDb.calls.length, 1, 'foreground does not need a device credential');

    const deviceDb = dbWith(user, [{ '?column?': 1 }]);
    assert.deepEqual(
      await recordingWriteEligibility(
        deviceDb,
        request({ isDeviceSync: true, deviceInstallId: 'android-install-123' }),
      ),
      { allowed: true },
    );
  });

  it('gates all seven worker handshake routes but leaves playback on its read authorizer', () => {
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'calls.js'),
      'utf8',
    );
    const workerRoutes = [
      ['get', '/:callId/recording/status'],
      ['post', '/:callId/recording/upload-url'],
      ['post', '/:callId/recording/confirm'],
      ['post', '/:callId/recording/multipart/init'],
      ['get', '/:callId/recording/multipart/status'],
      ['post', '/:callId/recording/multipart/part-url'],
      ['post', '/:callId/recording/multipart/complete'],
    ];
    for (const [method, route] of workerRoutes) {
      const marker = `router.${method}('${route}'`;
      const start = source.indexOf(marker);
      assert.notEqual(start, -1, `${marker} exists`);
      const handler = source.indexOf('async (req, res, next)', start);
      assert.notEqual(handler, -1, `${marker} has a handler`);
      assert.match(
        source.slice(start, handler),
        /requireRecordingWriteEligibility/,
        `${marker} revalidates current write eligibility before its handler`,
      );
    }

    const playbackStart = source.indexOf("router.get('/:callId/recording/url'");
    const playbackHandler = source.indexOf('async (req, res, next)', playbackStart);
    assert.ok(playbackStart >= 0 && playbackHandler > playbackStart);
    assert.doesNotMatch(
      source.slice(playbackStart, playbackHandler),
      /requireRecordingWriteEligibility/,
      'existing-recording playback remains governed by the separate read-side policy',
    );
  });
});
