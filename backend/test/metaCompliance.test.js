'use strict';

process.env.META_APP_ID = process.env.META_APP_ID || '123456789';
process.env.META_APP_SECRET = process.env.META_APP_SECRET || 'meta-compliance-test-secret';
process.env.META_INSTAGRAM_APP_ID = process.env.META_INSTAGRAM_APP_ID || '987654321';
process.env.META_INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET
  || 'instagram-compliance-test-secret';
process.env.DB_ENCRYPTION_KEY = process.env.DB_ENCRYPTION_KEY || '11'.repeat(32);
process.env.API_BASE_URL = process.env.API_BASE_URL || 'https://api.example.test';

const { describe, it, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const express = require('express');
const metaCompliance = require('../src/services/metaCompliance');
const channelConnections = require('../src/services/channelConnections');
const oauthStore = require('../src/services/facebookOAuthStore');
const metaWebhookSpool = require('../src/services/metaWebhookSpool');
const { encrypt } = require('../src/services/encrypt');
const { createRouter } = require('../src/routes/metaComplianceCallbacks');
const metaGraph = require('../src/services/metaGraph');

const APP_SECRET = process.env.META_APP_SECRET;
const INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET;

function signPayload(payload, secret = APP_SECRET) {
  const encoded = Buffer.from(JSON.stringify(payload)).toString('base64url');
  const signature = crypto.createHmac('sha256', secret).update(encoded).digest('base64url');
  return `${signature}.${encoded}`;
}

function fakePool(handler) {
  const calls = [];
  const client = {
    async query(sql, params = []) {
      const text = String(sql).replace(/\s+/g, ' ').trim();
      calls.push({ text, params });
      return handler(text, params, calls);
    },
    release() {},
  };
  return { calls, connect: async () => client };
}

describe('Meta signed_request verification', () => {
  it('accepts a valid HMAC-SHA256 request and rejects tampering/app mismatch', () => {
    const request = signPayload({
      algorithm: 'HMAC-SHA256', user_id: '987654321', app_id: process.env.META_APP_ID,
    });
    assert.deepEqual(metaCompliance.parseSignedRequest(request), { userId: '987654321' });

    const [signature, payload] = request.split('.');
    const tampered = `${signature}.${Buffer.from(JSON.stringify({
      algorithm: 'HMAC-SHA256', user_id: '111111111', app_id: process.env.META_APP_ID,
    })).toString('base64url')}`;
    assert.throws(() => metaCompliance.parseSignedRequest(tampered), /invalid_signed_request/);
    assert.throws(
      () => metaCompliance.parseSignedRequest(signPayload({
        algorithm: 'HMAC-SHA256', user_id: '987654321', app_id: 'another-app',
      })),
      /signed_request_app_mismatch/,
    );
    assert.ok(payload);
  });

  it('accepts Meta-compatible trailing base64url padding', () => {
    const pad = (value) => value.padEnd(value.length + ((4 - (value.length % 4)) % 4), '=');
    const encoded = pad(Buffer.from(JSON.stringify({
      algorithm: 'HMAC-SHA256', user_id: '987654321', app_id: process.env.META_APP_ID,
    })).toString('base64url'));
    const signature = pad(crypto.createHmac('sha256', APP_SECRET)
      .update(encoded).digest('base64url'));
    assert.deepEqual(metaCompliance.parseSignedRequest(`${signature}.${encoded}`), {
      userId: '987654321',
    });
  });

  it('stores a stable keyed reference, not the raw app-scoped user id', () => {
    const ref = metaCompliance.metaUserRef('987654321');
    const legacyExpected = crypto.createHmac(
      'sha256', Buffer.from(process.env.DB_ENCRYPTION_KEY, 'hex'),
    ).update('meta-oauth-user:987654321').digest('hex');
    assert.match(ref, /^[a-f0-9]{64}$/);
    assert.equal(ref.includes('987654321'), false);
    assert.equal(ref, legacyExpected, 'the existing Facebook/Page reference remains unchanged');
    assert.equal(ref, metaCompliance.metaUserRef('987654321'));
    assert.notEqual(ref, metaCompliance.metaUserRef('987654322'));
  });

  it('accepts the paired Instagram app credential in a separate compliance domain', () => {
    const profileId = '178900000000001';
    const request = signPayload({
      algorithm: 'HMAC-SHA256',
      user_id: profileId,
      app_id: process.env.META_INSTAGRAM_APP_ID,
    }, INSTAGRAM_APP_SECRET);
    const parsed = metaCompliance.parseSignedRequest(request);
    assert.deepEqual(parsed, { userId: `instagram_business:${profileId}` });
    assert.equal(
      metaCompliance.metaUserRef(parsed.userId),
      metaCompliance.instagramBusinessUserRef(profileId),
    );
    assert.notEqual(
      metaCompliance.instagramBusinessUserRef(profileId),
      metaCompliance.metaUserRef(profileId),
      'identical numeric ids in the Facebook and Instagram apps must not collide',
    );
  });

  it('rejects signatures whose app id belongs to the other configured credential pair', () => {
    assert.throws(
      () => metaCompliance.parseSignedRequest(signPayload({
        algorithm: 'HMAC-SHA256',
        user_id: '178900000000001',
        app_id: process.env.META_INSTAGRAM_APP_ID,
      }, APP_SECRET)),
      /signed_request_app_mismatch/,
    );
    assert.throws(
      () => metaCompliance.parseSignedRequest(signPayload({
        algorithm: 'HMAC-SHA256',
        user_id: '178900000000001',
        app_id: process.env.META_APP_ID,
      }, INSTAGRAM_APP_SECRET)),
      /signed_request_app_mismatch/,
    );
  });

  it('issues stateless alphanumeric completion codes that reject modification', () => {
    const code = metaCompliance.issueDeletionConfirmation();
    assert.match(code, /^[a-f0-9]{96}$/);
    assert.equal(metaCompliance.verifyDeletionConfirmation(code), true);
    const changed = `${code.slice(0, -1)}${code.endsWith('0') ? '1' : '0'}`;
    assert.equal(metaCompliance.verifyDeletionConfirmation(changed), false);
  });
});

describe('OAuth authorizer capture', () => {
  it('fetches the app-scoped authorizing user id without exposing the token in the URL', async () => {
    const originalFetch = global.fetch;
    let request;
    global.fetch = async (url, options) => {
      request = { url: String(url), options };
      return new Response(JSON.stringify({ id: '987654321' }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });
    };
    try {
      assert.deepEqual(await metaGraph.fetchUserIdentity('user-token-secret'), { id: '987654321' });
      assert.match(request.url, /\/me\?fields=id$/);
      assert.equal(request.url.includes('user-token-secret'), false);
      assert.equal(request.options.headers.Authorization, 'Bearer user-token-secret');
    } finally {
      global.fetch = originalFetch;
    }
  });
});

describe('Meta compliance database scoping', () => {
  const originals = {
    tableReady: channelConnections.tableReady,
    invalidate: channelConnections.invalidateResolvedAccounts,
    deleteOAuth: oauthStore.deleteByMetaUserRef,
    redactSpool: metaWebhookSpool.redactAccounts,
  };

  after(() => {
    channelConnections.tableReady = originals.tableReady;
    channelConnections.invalidateResolvedAccounts = originals.invalidate;
    oauthStore.deleteByMetaUserRef = originals.deleteOAuth;
    metaWebhookSpool.redactAccounts = originals.redactSpool;
  });

  it('deauthorizes exact linked rows, clears tokens, frees routing ids, and is idempotent', async () => {
    channelConnections.tableReady = async () => true;
    channelConnections.invalidateResolvedAccounts = () => {};
    oauthStore.deleteByMetaUserRef = async () => 1;
    let selectCount = 0;
    const pool = fakePool((sql) => {
      if (sql === 'BEGIN' || sql === 'COMMIT') return { rows: [], rowCount: 0 };
      if (sql.startsWith('SELECT pg_advisory_xact_lock')) return { rows: [{}], rowCount: 1 };
      if (sql.startsWith('SELECT platform,external_account_id')) {
        return selectCount === 0
          ? { rows: [{ platform: 'facebook', external_account_id: 'PAGE1' }], rowCount: 1 }
          : { rows: [], rowCount: 0 };
      }
      if (sql.startsWith('SELECT id,tenant_id,platform,external_account_id')) {
        selectCount += 1;
        return selectCount === 1
          ? { rows: [{
            id: '00000000-0000-4000-8000-000000000001',
            tenant_id: '00000000-0000-4000-8000-000000000010',
            platform: 'facebook',
            external_account_id: 'PAGE1',
          }], rowCount: 1 }
          : { rows: [], rowCount: 0 };
      }
      if (sql.startsWith('UPDATE anvatrix.channel_connections')) return { rows: [], rowCount: 1 };
      throw new Error(`unexpected query: ${sql}`);
    });

    const first = await metaCompliance.deauthorizeByUserRef('a'.repeat(64), pool);
    const second = await metaCompliance.deauthorizeByUserRef('a'.repeat(64), pool);
    assert.equal(first.connectionsRevoked, 1);
    assert.equal(second.connectionsRevoked, 0);
    const update = pool.calls.find((call) => call.text.startsWith('UPDATE anvatrix.channel_connections'));
    assert.match(update.text, /status='revoked'/);
    assert.match(update.text, /page_token_enc=NULL/);
    assert.match(update.text, /external_account_id='revoked:' \|\| id::text/);
    assert.deepEqual(update.params[0], ['00000000-0000-4000-8000-000000000001']);
    const lockCalls = pool.calls.filter((call) => call.text.startsWith('SELECT pg_advisory_xact_lock'));
    assert.deepEqual(lockCalls.slice(0, 2).map((call) => call.params[0]), [
      `meta:user:${'a'.repeat(64)}`,
      'meta:account:facebook:PAGE1',
    ]);
    const firstForUpdate = pool.calls.findIndex((call) => /FOR UPDATE$/.test(call.text));
    const accountLock = pool.calls.findIndex((call) => call.params[0] === 'meta:account:facebook:PAGE1');
    assert.ok(accountLock < firstForUpdate);
  });

  it('deletes only connection-scoped social/OAuth queue data and never CRM customers', async () => {
    channelConnections.tableReady = async () => true;
    channelConnections.invalidateResolvedAccounts = () => {};
    oauthStore.deleteByMetaUserRef = async () => 2;
    metaWebhookSpool.redactAccounts = async (connections) => {
      assert.equal(connections[0].external_account_id, 'PAGE1');
      return { available: true, rowsRedacted: 1, itemsRedacted: 4 };
    };
    const connectionId = '00000000-0000-4000-8000-000000000001';
    const identityId = '00000000-0000-4000-8000-000000000002';
    const pool = fakePool((sql) => {
      if (sql === 'BEGIN' || sql === 'COMMIT') return { rows: [], rowCount: 0 };
      if (sql.startsWith('SELECT pg_advisory_xact_lock')) return { rows: [{}], rowCount: 1 };
      if (sql.startsWith('SELECT platform,external_account_id')) {
        return { rows: [{ platform: 'facebook', external_account_id: 'PAGE1' }], rowCount: 1 };
      }
      if (sql.startsWith('SELECT id,tenant_id,platform,external_account_id')) {
        return { rows: [{
          id: connectionId,
          tenant_id: '00000000-0000-4000-8000-000000000010',
          platform: 'facebook',
          external_account_id: 'PAGE1',
        }], rowCount: 1 };
      }
      if (sql.startsWith('SELECT to_regclass')) return { rows: [{
        social_inbound_events: 'anvatrix.social_inbound_events',
        social_messages: 'anvatrix.social_messages',
        social_outbound_operations: 'anvatrix.social_outbound_operations',
        social_threads: 'anvatrix.social_threads',
        social_identities: 'anvatrix.social_identities',
        ai_inbound_jobs: 'anvatrix.ai_inbound_jobs',
      }], rowCount: 1 };
      if (sql.startsWith('DELETE FROM anvatrix.social_inbound_events')) return { rows: [], rowCount: 3 };
      if (sql.startsWith('DELETE FROM anvatrix.social_messages')) return { rows: [], rowCount: 5 };
      if (sql.startsWith('DELETE FROM anvatrix.social_outbound_operations')) {
        return { rows: [], rowCount: 4 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.social_threads')) {
        return { rows: [{ identity_id: identityId }], rowCount: 1 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.social_identities')) return { rows: [], rowCount: 1 };
      if (sql.startsWith('DELETE FROM anvatrix.ai_inbound_jobs')) return { rows: [], rowCount: 2 };
      if (sql.startsWith('DELETE FROM anvatrix.channel_connections')) return { rows: [], rowCount: 1 };
      throw new Error(`unexpected query: ${sql}`);
    });

    const out = await metaCompliance.deleteDataByUserRef('b'.repeat(64), pool);
    assert.deepEqual(out, {
      connectionsDeleted: 1,
      oauthSessionsDeleted: 2,
      inboundEventsDeleted: 3,
      outboundOperationsDeleted: 4,
      messagesDeleted: 5,
      threadsDeleted: 1,
      identitiesDeleted: 1,
      inboundJobsDeleted: 2,
      spoolRowsRedacted: 1,
      spoolItemsRedacted: 4,
    });
    const sql = pool.calls.map((call) => call.text).join('\n');
    assert.doesNotMatch(sql, /DELETE FROM anvatrix\.customers/i);
    assert.doesNotMatch(sql, /DELETE FROM anvatrix\.customer_sources/i);
    assert.match(sql, /DELETE FROM anvatrix\.social_messages\s+WHERE connection_id=ANY\(\$1::uuid\[\]\)/);
    assert.match(sql, /DELETE FROM anvatrix\.social_threads t[\s\S]*NOT EXISTS \([\s\S]*FROM anvatrix\.social_messages m/);
    assert.match(sql, /DELETE FROM anvatrix\.social_outbound_operations[\s\S]*connection_id'[\s\S]*ANY\(\$1::text\[\]\)/);
    assert.match(sql, /DELETE FROM anvatrix\.social_threads t[\s\S]*FROM anvatrix\.social_outbound_operations o/);
    assert.match(sql, /DELETE FROM anvatrix\.ai_inbound_jobs WHERE connection_id=ANY\(\$1::uuid\[\]\)/);
    assert.doesNotMatch(sql, /j\.page_id=c\.fb_page_id/);
    assert.doesNotMatch(sql, /USING anvatrix\.channel_connections c/);
    for (const call of pool.calls.filter((item) => /DELETE FROM anvatrix\.(social_|ai_inbound|channel_)/.test(item.text))) {
      assert.deepEqual(call.params[0], call.text.includes('social_identities') ? [identityId] : [connectionId]);
    }
  });

  it('keeps later same-Page reconnect jobs/messages when an earlier authorizer requests deletion', async () => {
    const oldConnectionId = '00000000-0000-4000-8000-000000000011';
    const reconnectedId = '00000000-0000-4000-8000-000000000012';
    const tenantId = '00000000-0000-4000-8000-000000000010';
    channelConnections.tableReady = async () => true;
    channelConnections.invalidateResolvedAccounts = () => {};
    oauthStore.deleteByMetaUserRef = async () => 0;
    metaWebhookSpool.redactAccounts = async (connections) => {
      assert.deepEqual(connections.map((row) => row.id), [oldConnectionId]);
      return { available: true, rowsRedacted: 0, itemsRedacted: 0 };
    };

    const pool = fakePool((sql, params) => {
      if (sql === 'BEGIN' || sql === 'COMMIT') return { rows: [], rowCount: 0 };
      if (sql.startsWith('SELECT pg_advisory_xact_lock')) return { rows: [{}], rowCount: 1 };
      if (sql.startsWith('SELECT platform,external_account_id')) {
        // The original authorization is now a tombstone. The same Page was
        // subsequently connected under another authorizer as a new row.
        return {
          rows: [{ platform: 'facebook', external_account_id: `revoked:${oldConnectionId}` }],
          rowCount: 1,
        };
      }
      if (sql.startsWith('SELECT id,tenant_id,platform,external_account_id')) {
        return { rows: [{
          id: oldConnectionId,
          tenant_id: tenantId,
          platform: 'facebook',
          external_account_id: `revoked:${oldConnectionId}`,
        }], rowCount: 1 };
      }
      if (sql.startsWith('SELECT to_regclass')) return { rows: [{
        social_inbound_events: null,
        social_messages: 'anvatrix.social_messages',
        social_outbound_operations: 'anvatrix.social_outbound_operations',
        social_threads: 'anvatrix.social_threads',
        social_identities: 'anvatrix.social_identities',
        ai_inbound_jobs: 'anvatrix.ai_inbound_jobs',
      }], rowCount: 1 };
      if (sql.startsWith('DELETE FROM anvatrix.social_messages')) {
        assert.deepEqual(params[0], [oldConnectionId]);
        assert.match(sql, /WHERE connection_id=ANY\(\$1::uuid\[\]\)/);
        assert.equal(params[0].includes(reconnectedId), false);
        return { rows: [], rowCount: 2 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.social_outbound_operations')) {
        assert.deepEqual(params[0], [oldConnectionId]);
        assert.match(sql, /request_payload->>'connection_id'=ANY\(\$1::text\[\]\)/);
        assert.equal(params[0].includes(reconnectedId), false);
        return { rows: [], rowCount: 1 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.social_threads')) {
        assert.deepEqual(params[0], [oldConnectionId]);
        assert.match(sql, /t\.connection_id=ANY\(\$1::uuid\[\]\)/);
        assert.match(sql, /NOT EXISTS \([\s\S]*m\.thread_id=t\.id/);
        assert.match(sql, /NOT EXISTS \([\s\S]*o\.thread_id=t\.id/);
        // A new-generation message survives, so the reused thread is retained.
        return { rows: [], rowCount: 0 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.ai_inbound_jobs')) {
        assert.deepEqual(params[0], [oldConnectionId]);
        assert.match(sql, /WHERE connection_id=ANY\(\$1::uuid\[\]\)/);
        assert.doesNotMatch(sql, /page_id|fb_page_id|tenant_id|USING/i);
        assert.equal(params[0].includes(reconnectedId), false);
        return { rows: [], rowCount: 1 };
      }
      if (sql.startsWith('DELETE FROM anvatrix.channel_connections')) {
        assert.deepEqual(params[0], [oldConnectionId]);
        assert.equal(params[0].includes(reconnectedId), false);
        return { rows: [], rowCount: 1 };
      }
      throw new Error(`unexpected query: ${sql}`);
    });

    const out = await metaCompliance.deleteDataByUserRef('f'.repeat(64), pool);
    assert.equal(out.connectionsDeleted, 1);
    assert.equal(out.inboundJobsDeleted, 1);
    assert.equal(out.outboundOperationsDeleted, 1);
    assert.equal(out.messagesDeleted, 2);
    assert.equal(out.threadsDeleted, 0);

    const jobDelete = pool.calls.find((call) => (
      call.text.startsWith('DELETE FROM anvatrix.ai_inbound_jobs')
    ));
    assert.ok(jobDelete);
    assert.deepEqual(jobDelete.params[0], [oldConnectionId]);
  });

  it('rolls back before deletion when encrypted spool redaction is not ready', async () => {
    channelConnections.tableReady = async () => true;
    channelConnections.invalidateResolvedAccounts = () => {};
    oauthStore.deleteByMetaUserRef = async () => 0;
    metaWebhookSpool.redactAccounts = async () => {
      throw new metaWebhookSpool.MetaWebhookSpoolMigrationError();
    };
    const pool = fakePool((sql) => {
      if (sql === 'BEGIN' || sql === 'ROLLBACK') return { rows: [], rowCount: 0 };
      if (sql.startsWith('SELECT pg_advisory_xact_lock')) return { rows: [{}], rowCount: 1 };
      if (sql.startsWith('SELECT platform,external_account_id')) {
        return { rows: [{ platform: 'facebook', external_account_id: 'PAGE1' }], rowCount: 1 };
      }
      if (sql.startsWith('SELECT id,tenant_id,platform,external_account_id')) {
        return { rows: [{
          id: '00000000-0000-4000-8000-000000000001',
          tenant_id: '00000000-0000-4000-8000-000000000010',
          platform: 'facebook',
          external_account_id: 'PAGE1',
        }], rowCount: 1 };
      }
      throw new Error(`unexpected query: ${sql}`);
    });

    await assert.rejects(
      () => metaCompliance.deleteDataByUserRef('c'.repeat(64), pool),
      (error) => error.code === 'meta_webhook_spool_not_ready' && error.status === 503,
    );
    const sql = pool.calls.map((call) => call.text).join('\n');
    assert.match(sql, /ROLLBACK/);
    assert.doesNotMatch(sql, /COMMIT/);
    assert.doesNotMatch(sql, /DELETE FROM anvatrix\./);
  });
});

describe('OAuth compliance linkage envelope', () => {
  function readyRow(requiredColumns) {
    return {
      t: 'anvatrix.facebook_oauth_sessions',
      required_columns: requiredColumns,
      contract_columns: requiredColumns,
      expiry_index: true,
      tenant_user_index: true,
      has_primary_key: true,
      has_tenant_fk: true,
      has_id_check: true,
      has_status_check: true,
      rls_enabled: true,
      rls_forced: true,
      tenant_policy: true,
      platform_policy: true,
      current_role_crud: true,
    };
  }

  it('reads the encrypted user reference and deletes only matching OAuth handoffs', async () => {
    const ref = 'd'.repeat(64);
    const matching = encrypt(JSON.stringify({ pages: [{ id: 'PAGE1' }], metaUserRef: ref }));
    const other = encrypt(JSON.stringify({ pages: [{ id: 'PAGE2' }], metaUserRef: 'e'.repeat(64) }));
    const calls = [];
    const queryable = {
      async query(sql, params = []) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        calls.push({ text, params });
        if (text.startsWith("SELECT to_regclass('anvatrix.facebook_oauth_sessions')")) {
          return { rows: [readyRow(params[0].length)] };
        }
        if (text.startsWith('SELECT id,pages_enc')) {
          return { rows: [{ id: 'state-match', pages_enc: matching }, { id: 'state-other', pages_enc: other }] };
        }
        if (text.startsWith('DELETE FROM anvatrix.facebook_oauth_sessions')) {
          return { rows: [], rowCount: params[0].length };
        }
        throw new Error(`unexpected query: ${text}`);
      },
    };
    const deleted = await oauthStore.deleteByMetaUserRef(ref, queryable);
    assert.equal(deleted, 1);
    assert.deepEqual(calls.at(-1).params[0], ['state-match']);
  });
});

describe('Meta compliance public callback envelope', () => {
  let server;
  after(() => { if (server) server.close(); });

  it('does not call deletion for a bad signature and returns only Meta-compatible fields on success', async () => {
    let deletionCalls = 0;
    let confirmationCalls = 0;
    let failDeletion = false;
    const deauthorizationRefs = [];
    const fake = {
      ...metaCompliance,
      async deauthorizeByUserRef(userRef) {
        deauthorizationRefs.push(userRef);
      },
      async deleteDataByUserRef() {
        deletionCalls += 1;
        if (failDeletion) throw new metaCompliance.MetaComplianceError('meta_webhook_spool_not_ready', 503);
      },
      issueDeletionConfirmation() { confirmationCalls += 1; return 'c'.repeat(96); },
      deletionStatusUrl(code) { return `https://api.example.test/status?code=${code}`; },
      verifyDeletionConfirmation(code) { return code === 'c'.repeat(96); },
    };
    const app = express();
    app.use(express.urlencoded({ extended: false }));
    app.use('/v1/webhooks/meta', createRouter(fake));
    server = app.listen(0);
    await new Promise((resolve) => server.once('listening', resolve));
    const base = `http://127.0.0.1:${server.address().port}`;

    const bad = await fetch(`${base}/v1/webhooks/meta/data-deletion`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ signed_request: 'bad.request' }),
    });
    assert.equal(bad.status, 401);
    assert.equal(deletionCalls, 0);

    const good = await fetch(`${base}/v1/webhooks/meta/data-deletion`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ signed_request: signPayload({
        algorithm: 'HMAC-SHA256', user_id: '987654321', app_id: process.env.META_APP_ID,
      }) }),
    });
    assert.equal(good.status, 200);
    const body = await good.json();
    assert.deepEqual(Object.keys(body).sort(), ['confirmation_code', 'url']);
    assert.equal(deletionCalls, 1);
    assert.equal(confirmationCalls, 1);

    const instagramProfileId = '178900000000001';
    const directDeauthorize = await fetch(`${base}/v1/webhooks/meta/deauthorize`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        signed_request: signPayload({
          algorithm: 'HMAC-SHA256',
          user_id: instagramProfileId,
          app_id: process.env.META_INSTAGRAM_APP_ID,
        }, INSTAGRAM_APP_SECRET),
      }),
    });
    assert.equal(directDeauthorize.status, 200);
    assert.deepEqual(await directDeauthorize.json(), { ok: true });
    assert.deepEqual(deauthorizationRefs, [
      metaCompliance.instagramBusinessUserRef(instagramProfileId),
    ]);

    failDeletion = true;
    const unsafe = await fetch(`${base}/v1/webhooks/meta/data-deletion`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ signed_request: signPayload({
        algorithm: 'HMAC-SHA256', user_id: '987654321', app_id: process.env.META_APP_ID,
      }) }),
    });
    assert.equal(unsafe.status, 503);
    assert.equal(unsafe.headers.get('retry-after'), '60');
    assert.deepEqual(await unsafe.json(), { error: 'meta_webhook_spool_not_ready' });
    assert.equal(confirmationCalls, 1, 'no completed confirmation is issued before redaction');

    const status = await fetch(`${base}/v1/webhooks/meta/data-deletion/status?code=${'c'.repeat(96)}`);
    assert.equal(status.status, 200);
    assert.deepEqual(await status.json(), { status: 'completed' });
  });
});
