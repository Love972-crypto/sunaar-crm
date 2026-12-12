'use strict';

process.env.DB_ENCRYPTION_KEY = '7a'.repeat(32);
process.env.META_APP_SECRET = 'zz-meta-overflow-app-secret-123456789';
process.env.META_INSTAGRAM_APP_SECRET = 'zz-meta-overflow-instagram-secret-123456789';
process.env.META_VERIFY_TOKEN = 'zz-meta-overflow-verify';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const express = require('express');

const { config } = require('../src/config');
const { encrypt, decrypt } = require('../src/services/encrypt');
const channelConnections = require('../src/services/channelConnections');
const ingest = require('../src/services/metaWebhookIngest');
const spool = require('../src/services/metaWebhookSpool');
const sweeper = require('../src/jobs/metaWebhookSpoolSweeper');
const metaWebhooks = require('../src/routes/metaWebhooks');

const APP_SECRET = process.env.META_APP_SECRET;
const INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET;
const sign = (body, secret = APP_SECRET) => (
  `sha256=${crypto.createHmac('sha256', secret).update(body).digest('hex')}`
);

function overCapBody() {
  return JSON.stringify({
    object: 'page',
    entry: [{
      id: 'page-private-123',
      changes: [
        { field: 'leadgen', value: { page_id: 'page-private-123', leadgen_id: 'lead-private-1' } },
        { field: 'leadgen', value: { page_id: 'page-private-123', leadgen_id: 'lead-private-2' } },
      ],
    }],
  });
}

let server;
let baseUrl;

async function post(body, signature) {
  return fetch(`${baseUrl}/v1/webhooks/meta`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': signature },
    body,
  });
}

before(async () => {
  const app = express();
  app.use(express.json({ verify: (req, _res, raw) => { req.rawBody = raw; } }));
  app.use('/v1/webhooks/meta', metaWebhooks);
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});

after(() => { if (server) server.close(); });

function forceOverCap(t) {
  const previous = config.meta.maxLeadgenItems;
  config.meta.maxLeadgenItems = 1;
  t.after(() => { config.meta.maxLeadgenItems = previous; });
  t.mock.method(channelConnections, 'routingTableReady', async () => true);
}

describe('Meta overflow HMAC acknowledgement', { concurrency: false }, () => {
  it('spools a delivery exactly at the boundary instead of doing 100-style inline writes', async (t) => {
    const previous = config.meta.maxLeadgenItems;
    config.meta.maxLeadgenItems = 2;
    t.after(() => { config.meta.maxLeadgenItems = previous; });
    t.mock.method(channelConnections, 'routingTableReady', async () => true);
    let stored = 0;
    t.mock.method(spool, 'storeOverflow', async ({ leads, socialEvents }) => {
      stored += 1;
      assert.equal(leads.length + socialEvents.length, 2);
      return { duplicate: false, receiptRedactedItems: 0 };
    });

    const body = overCapBody();
    const response = await post(body, sign(body));

    assert.equal(response.status, 200);
    assert.equal(stored, 1);
    assert.equal((await response.json()).spooled, true);
  });

  it('freezes the direct Instagram credential before durable overflow storage', async (t) => {
    forceOverCap(t);
    let stored;
    t.mock.method(spool, 'storeOverflow', async (value) => {
      stored = value;
      return { duplicate: false, receiptRedactedItems: 0 };
    });
    const body = JSON.stringify({
      object: 'instagram',
      entry: [{
        id: 'IG-DIRECT-OVERFLOW',
        messaging: [
          {
            sender: { id: 'IG-USER-1' }, recipient: { id: 'IG-DIRECT-OVERFLOW' },
            timestamp: 1700000000000, message: { mid: 'ig-overflow-1', text: 'One' },
          },
          {
            sender: { id: 'IG-USER-2' }, recipient: { id: 'IG-DIRECT-OVERFLOW' },
            timestamp: 1700000000001, message: { mid: 'ig-overflow-2', text: 'Two' },
          },
        ],
      }],
    });

    const response = await post(body, sign(body, INSTAGRAM_APP_SECRET));

    assert.equal(response.status, 200);
    assert.equal((await response.json()).spooled, true);
    assert.equal(stored.signatureCredential, 'instagram_business');
    assert.equal(stored.socialEvents.length, 2);
  });

  it('verifies HMAC before routing or durable overflow storage', async (t) => {
    const previous = config.meta.maxLeadgenItems;
    config.meta.maxLeadgenItems = 1;
    t.after(() => { config.meta.maxLeadgenItems = previous; });
    let routingChecks = 0;
    let spoolWrites = 0;
    t.mock.method(channelConnections, 'routingTableReady', async () => {
      routingChecks += 1;
      return true;
    });
    t.mock.method(spool, 'storeOverflow', async () => {
      spoolWrites += 1;
      return { duplicate: false };
    });

    const response = await post(overCapBody(), 'sha256=deadbeef');

    assert.equal(response.status, 401);
    assert.equal(routingChecks, 0);
    assert.equal(spoolWrites, 0);
  });

  it('returns 200 only after the valid over-cap delivery is durably stored', async (t) => {
    forceOverCap(t);
    let stored;
    t.mock.method(spool, 'storeOverflow', async (value) => {
      stored = value;
      return { duplicate: false };
    });

    const body = overCapBody();
    const response = await post(body, sign(body));

    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      ok: true, spooled: true, items: 2, duplicate: false,
    });
    assert.ok(Buffer.isBuffer(stored.rawBody));
    assert.equal(stored.rawBody.toString('utf8'), body);
    assert.equal(stored.leads.length, 2);
    assert.equal(stored.signatureCredential, 'shared_meta');
  });

  it('dedupes a Meta retry while still acknowledging the durable row', async (t) => {
    forceOverCap(t);
    t.mock.method(spool, 'storeOverflow', async () => ({ duplicate: true }));
    const body = overCapBody();

    const response = await post(body, sign(body));

    assert.equal(response.status, 200);
    assert.equal((await response.json()).duplicate, true);
  });

  it('returns an explicit retryable 503 when the spool migration is missing', async (t) => {
    forceOverCap(t);
    t.mock.method(spool, 'storeOverflow', async () => {
      throw new spool.MetaWebhookSpoolMigrationError();
    });
    const body = overCapBody();

    const response = await post(body, sign(body));

    assert.equal(response.status, 503);
    assert.equal(response.headers.get('retry-after'), '60');
    assert.deepEqual(await response.json(), { error: 'meta_webhook_spool_not_ready' });
  });

  it('never false-acks a transient spool write failure', async (t) => {
    forceOverCap(t);
    t.mock.method(spool, 'storeOverflow', async () => { throw new Error('database unavailable'); });
    const body = overCapBody();

    const response = await post(body, sign(body));

    assert.equal(response.status, 503);
    assert.equal(response.headers.get('retry-after'), '60');
    assert.deepEqual(await response.json(), { error: 'meta_webhook_spool_unavailable' });
  });
});

function readyRow() {
  return {
    table_name: 'anvatrix.meta_webhook_spool',
    required_columns: spool.REQUIRED_COLUMNS.length,
    contract_columns: spool.REQUIRED_COLUMNS.length,
    id_primary: true,
    content_unique: true,
    checks_ready: true,
    claim_index: true,
    cleanup_index: true,
    route_refs_index: true,
    rls_off: true,
    platform_crud: true,
    tenant_denied: true,
    public_denied: true,
  };
}

describe('encrypted durable overflow storage', { concurrency: false }, () => {
  it('hash-dedupes retries and stores normalized PII only as AES-GCM ciphertext', async () => {
    const inserts = [];
    const queryable = {
      async query(sql, params = []) {
        const text = String(sql);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [], rowCount: 0 };
        if (text.includes("to_regclass('anvatrix.meta_webhook_spool')")) {
          return { rows: [readyRow()] };
        }
        if (text.includes('JOIN unnest')) {
          return { rows: [{
            id: '00000000-0000-4000-8000-000000000010',
            tenant_id: '00000000-0000-4000-8000-000000000011',
            platform: 'facebook',
            external_account_id: 'page-private-123',
          }] };
        }
        if (text.includes('INSERT INTO anvatrix.meta_webhook_spool')) {
          inserts.push({ sql: text, params });
          return { rows: [{
            id: '00000000-0000-4000-8000-000000000012',
            status: 'pending', cursor: 0, item_count: 2,
            duplicate: inserts.length > 1,
          }] };
        }
        throw new Error(`unexpected query: ${text}`);
      },
    };
    queryable.connect = async () => ({
      query: queryable.query.bind(queryable),
      release() {},
    });
    const body = Buffer.from(overCapBody());
    const leads = [
      { pageId: 'page-private-123', leadgenId: 'lead-private-1' },
      { pageId: 'page-private-123', leadgenId: 'lead-private-2' },
    ];

    const first = await spool.storeOverflow({ rawBody: body, leads }, queryable);
    const second = await spool.storeOverflow({ rawBody: body, leads }, queryable);

    assert.equal(first.duplicate, false);
    assert.equal(second.duplicate, true);
    assert.equal(inserts.length, 2);
    assert.equal(inserts[0].params[0], inserts[1].params[0], 'same raw body -> same digest key');
    assert.equal(inserts[0].params[0], spool.bodyHash(body));
    assert.match(inserts[0].sql, /ON CONFLICT \(body_sha256\) DO UPDATE/);
    assert.match(inserts[0].sql, /status='dead'/);
    assert.doesNotMatch(inserts[0].sql, /payload_enc=CASE/,
      'a dead retry must preserve its original receipt-time tenant routes');
    assert.equal(inserts[0].params[1].includes('lead-private-1'), false, 'PII is not plaintext');
    const envelope = JSON.parse(decrypt(inserts[0].params[1]));
    assert.equal(envelope.version, 2);
    assert.equal(envelope.signatureCredential, 'shared_meta');
    assert.equal(envelope.webhookAuthDomain, 'facebook_page');
    assert.equal(envelope.items[0].payload.leadgenId, 'lead-private-1');
    assert.equal(envelope.items[0].route.tenantId, '00000000-0000-4000-8000-000000000011');
    assert.equal(envelope.items[0].route.webhookAuthDomain, 'facebook_page');
    assert.deepEqual(inserts[0].params[2], [
      spool.routeRef('facebook', '00000000-0000-4000-8000-000000000010'),
    ]);
    assert.equal(inserts[0].params[3], 2);
    assert.notEqual(
      spool.bodyHash(body, 'shared_meta'),
      spool.bodyHash(body, 'instagram_business'),
      'the same raw body cannot collide across Meta auth domains',
    );
  });

  it('reports a partial/missing migration as not ready', async () => {
    for (const missing of [
      'contract_columns', 'checks_ready', 'cleanup_index', 'route_refs_index', 'public_denied',
    ]) {
      const queryable = {
        query: async () => ({ rows: [{ ...readyRow(), [missing]: false }] }),
      };
      // eslint-disable-next-line no-await-in-loop
      assert.equal(await spool.tableReady(queryable), false, `${missing} is a hard gate`);
    }
  });

  it('guards role privilege probes when the spool relation is absent', async () => {
    let readinessSql = '';
    const queryable = {
      async query(sql) {
        readinessSql = String(sql);
        return { rows: [{ ...readyRow(), table_name: null }] };
      },
    };

    assert.equal(await spool.tableReady(queryable), false);
    assert.match(readinessSql,
      /CASE WHEN to_regclass\('anvatrix\.meta_webhook_spool'\) IS NULL\s+OR to_regrole\('anvatrix_platform_app'\) IS NULL THEN FALSE/);
    assert.match(readinessSql,
      /CASE WHEN to_regclass\('anvatrix\.meta_webhook_spool'\) IS NULL THEN FALSE\s+WHEN to_regrole\('anvatrix_app'\) IS NULL THEN TRUE/);
    assert.match(readinessSql,
      /column_name IN \('cursor','attempts'\)[\s\S]+regexp_replace[\s\S]+='0'/);
    assert.match(readinessSql,
      /column_name='status'[\s\S]+regexp_replace[\s\S]+pending''::text/);
    assert.doesNotMatch(readinessSql, /column_default ILIKE '%(?:pending|now)%'/i);
    assert.doesNotMatch(readinessSql, /column_default,''\)\s*~\s*'[01]'/i);
  });

  it('migration converges a compatible partial table instead of being fresh-create-only', () => {
    const migration = fs.readFileSync(
      path.join(__dirname, '../db/migrate-meta-webhook-spool.sql'), 'utf8',
    );
    for (const column of spool.REQUIRED_COLUMNS) {
      assert.match(migration, new RegExp(`ADD COLUMN IF NOT EXISTS ${column}\\s`, 'i'));
    }
    assert.match(migration, /ALTER COLUMN body_sha256 SET NOT NULL/i);
    assert.match(migration, /ALTER COLUMN body_sha256 DROP DEFAULT/i);
    assert.match(migration, /ALTER COLUMN processing_started_at DROP DEFAULT/i);
    assert.match(migration, /DROP CONSTRAINT IF EXISTS meta_webhook_spool_cursor_item_count_check/i);
    assert.match(migration, /ADD CONSTRAINT meta_webhook_spool_cursor_item_count_check/i);
    assert.match(migration, /DROP INDEX IF EXISTS anvatrix\.ix_meta_webhook_spool_terminal_cleanup/i);
    assert.match(migration,
      /CREATE INDEX ix_meta_webhook_spool_terminal_cleanup[\s\S]+WHERE status='done'/i);
    assert.match(migration,
      /CREATE INDEX ix_meta_webhook_spool_route_refs[\s\S]+USING GIN \(route_refs\)/i);
    assert.match(migration, /non-empty meta_webhook_spool requires an application-assisted route_refs backfill/i);
    assert.match(migration, /meta_webhook_spool contains a NULL route_refs manifest/i);
    assert.match(migration, /ALTER TABLE anvatrix\.meta_webhook_spool DISABLE ROW LEVEL SECURITY/i);
    const checker = fs.readFileSync(path.join(__dirname, '../db/check-migrations.js'), 'utf8');
    assert.match(checker, /meta_webhook_spool exact runtime contract/i);
    assert.match(checker,
      /column_name IN \('cursor','attempts'\)[\s\S]+regexp_replace[\s\S]+='0'/i);
  });

  it('keeps the mixed-tenant spool denied to tenant/public roles across RLS reruns', () => {
    const migration = fs.readFileSync(
      path.join(__dirname, '../db/migrate-meta-webhook-spool.sql'), 'utf8',
    );
    const rls = fs.readFileSync(path.join(__dirname, '../db/rls.sql'), 'utf8');

    assert.match(migration, /REVOKE ALL ON TABLE anvatrix\.meta_webhook_spool FROM PUBLIC/);
    assert.match(migration, /REVOKE ALL ON TABLE anvatrix\.meta_webhook_spool FROM anvatrix_app/);
    assert.match(rls, /REVOKE ALL PRIVILEGES ON TABLE anvatrix\.meta_webhook_spool FROM anvatrix_app/);
  });

  it('uses domain-separated keyed route refs and redacts unknown-account PII before encryption', async () => {
    const ref = spool.routeRef('facebook', 'connection-generation-1');
    assert.match(ref, /^[a-f0-9]{64}$/);
    assert.equal(ref.includes('page-private-123'), false);
    assert.equal(ref, spool.routeRef('facebook', 'connection-generation-1'));
    assert.notEqual(ref, spool.routeRef('instagram', 'connection-generation-1'));

    const frozen = await spool.freezeRoutes([{
      type: 'leadgen',
      payload: {
        pageId: 'unlinked-page', leadgenId: 'unknown-private-lead', email: 'pii@example.test',
      },
    }], { query: async () => ({ rows: [] }) });

    assert.deepEqual(frozen, [{ type: 'redacted', payload: null, route: null }]);
    assert.equal(spool.encodeEnvelope(frozen).includes('pii@example.test'), false);

    const createdAt = new Date('2026-07-11T12:00:00Z');
    const stale = await spool.freezeRoutes([{
      type: 'leadgen',
      payload: {
        pageId: 'REASSIGNED', leadgenId: 'old-owner',
        createdTime: Math.floor((createdAt.getTime() - 60_000) / 1000),
      },
    }], { query: async () => ({ rows: [{
      id: 'new-owner-generation', tenant_id: 'tenant-b', platform: 'facebook',
      external_account_id: 'REASSIGNED', created_at: createdAt,
    }] }) });
    assert.deepEqual(stale, [{ type: 'redacted', payload: null, route: null }]);

    const missingTimestamp = await spool.freezeRoutes([{
      type: 'leadgen',
      payload: { pageId: 'REASSIGNED', leadgenId: 'owner-ambiguous', createdTime: null },
    }], { query: async () => ({ rows: [{
      id: 'new-owner-generation', tenant_id: 'tenant-b', platform: 'facebook',
      external_account_id: 'REASSIGNED', created_at: createdAt,
    }] }) });
    assert.deepEqual(missingTimestamp, [{ type: 'redacted', payload: null, route: null }]);
  });

  it('freezes only an Instagram route whose capability matches the verified credential', async () => {
    const createdAt = new Date('2026-07-11T10:00:00Z');
    const item = {
      type: 'social',
      payload: {
        platform: 'instagram', accountId: 'IG-AUTH-DOMAIN',
        externalEventId: 'ig-auth-event', kind: 'message', threadKey: 'dm:IG-U1',
        occurredAt: '2026-07-11T10:01:00.000Z', providerTimestampPresent: true,
      },
    };
    const queryable = {
      query: async () => ({ rows: [{
        id: 'connection-direct', tenant_id: 'tenant-direct', platform: 'instagram',
        external_account_id: 'IG-AUTH-DOMAIN', created_at: createdAt,
        capabilities: { instagram_auth_variant: 'instagram_business' },
      }] }),
    };

    const direct = await spool.freezeRoutes([item], queryable, {
      signatureCredential: 'instagram_business',
    });
    const shared = await spool.freezeRoutes([item], queryable, {
      signatureCredential: 'shared_meta',
    });

    assert.equal(direct[0].route.webhookAuthDomain, 'instagram_business');
    assert.deepEqual(shared, [{ type: 'redacted', payload: null, route: null }]);
  });

  it('redacts only the exact connection generation after disconnect/reclaim', async () => {
    const facebook = {
      type: 'leadgen',
      payload: { pageId: 'PAGE1', leadgenId: 'lead-delete-me', email: 'delete@example.test' },
      route: {
        tenantId: 'tenant-a', connectionId: 'connection-a',
        platform: 'facebook', externalAccountId: 'PAGE1',
      },
    };
    const replacementOwner = {
      type: 'social',
      payload: { platform: 'facebook', accountId: 'PAGE1', body: 'keep replacement tenant' },
      route: {
        tenantId: 'tenant-b', connectionId: 'connection-b',
        platform: 'facebook', externalAccountId: 'PAGE1',
      },
    };
    let update;
    const queryable = {
      async query(sql, params = []) {
        const text = String(sql);
        if (text.includes('information_schema.columns')) return { rows: [readyRow()] };
        if (text.includes("SELECT to_regclass('anvatrix.meta_webhook_spool') AS table_name")) {
          return { rows: [{ table_name: 'anvatrix.meta_webhook_spool' }] };
        }
        if (text.includes('WHERE route_refs &&')) {
          assert.deepEqual(params[0], [spool.routeRef('facebook', 'connection-a')]);
          return { rows: [{
            id: 'spool-row-1',
            payload_enc: spool.encodeEnvelope([facebook, replacementOwner]),
            route_refs: spool.routeRefsForItems([facebook, replacementOwner]),
          }] };
        }
        if (text.includes('UPDATE anvatrix.meta_webhook_spool')) {
          update = { text, params };
          return { rows: [], rowCount: 1 };
        }
        throw new Error(`unexpected redaction query: ${text}`);
      },
    };

    const result = await spool.redactAccounts([
      { id: 'connection-a', platform: 'facebook', external_account_id: 'PAGE1' },
    ], queryable);

    assert.deepEqual(result, { available: true, rowsRedacted: 1, itemsRedacted: 1 });
    const envelope = spool.decodeEnvelope(update.params[1]);
    assert.deepEqual(envelope.items[0], { type: 'redacted', payload: null, route: null });
    assert.equal(envelope.items[1].payload.body, 'keep replacement tenant');
    assert.equal(JSON.stringify(envelope).includes('delete@example.test'), false);
    assert.deepEqual(update.params[2], [spool.routeRef('facebook', 'connection-b')]);
  });

  it('serializes overflow receipt with deletion so completion cannot be followed by stored PII', async () => {
    let releaseConnectionLock;
    const connectionReleased = new Promise((resolve) => { releaseConnectionLock = resolve; });
    let allowInsert;
    const insertAllowed = new Promise((resolve) => { allowInsert = resolve; });
    let reachedInsert;
    const atInsert = new Promise((resolve) => { reachedInsert = resolve; });
    let lockHeld = false;
    let stored;
    let redacted;
    const storeClient = {
      async query(sql, params = []) {
        const text = String(sql);
        if (text === 'BEGIN' || text === 'ROLLBACK') return { rows: [] };
        if (text.includes('JOIN unnest')) {
          assert.match(text, /ORDER BY cc\.id/);
          assert.match(text, /FOR UPDATE OF cc/);
          lockHeld = true;
          return { rows: [{
            id: 'connection-a', tenant_id: 'tenant-a', platform: 'facebook',
            external_account_id: 'PAGE1', created_at: new Date('2026-07-11T10:00:00Z'),
          }] };
        }
        if (text.includes('INSERT INTO anvatrix.meta_webhook_spool')) {
          reachedInsert();
          await insertAllowed;
          stored = { id: 'spool-serialized', payload_enc: params[1], route_refs: params[2] };
          return { rows: [{
            id: stored.id, status: 'pending', cursor: 0, item_count: params[3], duplicate: false,
          }] };
        }
        if (text === 'COMMIT') {
          lockHeld = false;
          releaseConnectionLock();
          return { rows: [] };
        }
        throw new Error(`unexpected serialized store query: ${text}`);
      },
      release() {},
    };
    const storePool = {
      query: async (sql) => {
        assert.match(String(sql), /information_schema\.columns/);
        return { rows: [readyRow()] };
      },
      connect: async () => storeClient,
    };
    const deletionClient = {
      async query(sql, params = []) {
        const text = String(sql);
        if (text.includes('information_schema.columns')) return { rows: [readyRow()] };
        if (text.includes("SELECT to_regclass('anvatrix.meta_webhook_spool') AS table_name")) {
          return { rows: [{ table_name: 'anvatrix.meta_webhook_spool' }] };
        }
        if (text.includes('WHERE route_refs &&')) {
          if (lockHeld) await connectionReleased;
          return { rows: [stored] };
        }
        if (text.includes('UPDATE anvatrix.meta_webhook_spool')) {
          redacted = { payload_enc: params[1], route_refs: params[2] };
          return { rows: [], rowCount: 1 };
        }
        throw new Error(`unexpected serialized deletion query: ${text}`);
      },
    };
    const receipt = spool.storeOverflow({
      rawBody: Buffer.from('{"signed":"body"}'),
      leads: [{
        pageId: 'PAGE1', leadgenId: 'lead-private', email: 'delete-me@example.test',
        createdTime: Math.floor(new Date('2026-07-11T10:01:00Z').getTime() / 1000),
      }],
    }, storePool);
    await atInsert;
    let deletionFinished = false;
    const deletion = spool.redactAccounts([
      { id: 'connection-a', platform: 'facebook', external_account_id: 'revoked:connection-a' },
    ], deletionClient).then((value) => { deletionFinished = true; return value; });
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(deletionFinished, false, 'deletion waits for the receipt-time connection lock');

    allowInsert();
    await receipt;
    await deletion;
    const envelope = spool.decodeEnvelope(redacted.payload_enc);
    assert.deepEqual(envelope.items, [{ type: 'redacted', payload: null, route: null }]);
    assert.deepEqual(redacted.route_refs, []);
    assert.equal(JSON.stringify(envelope).includes('delete-me@example.test'), false);

    // Reverse order: if deletion already removed the connection generation, the
    // later signed receipt is still durable but contains only a redacted placeholder.
    let lateInsert;
    const lateClient = {
      async query(sql, params = []) {
        const text = String(sql);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('JOIN unnest')) return { rows: [] };
        if (text.includes('INSERT INTO anvatrix.meta_webhook_spool')) {
          lateInsert = params;
          return { rows: [{ id: 'late', status: 'pending', cursor: 0, item_count: 1, duplicate: false }] };
        }
        throw new Error(`unexpected late-receipt query: ${text}`);
      },
      release() {},
    };
    await spool.storeOverflow({
      rawBody: Buffer.from('{"signed":"late"}'),
      leads: [{ pageId: 'PAGE1', leadgenId: 'late-private', email: 'late@example.test' }],
    }, {
      query: async () => ({ rows: [readyRow()] }),
      connect: async () => lateClient,
    });
    assert.deepEqual(spool.decodeEnvelope(lateInsert[1]).items,
      [{ type: 'redacted', payload: null, route: null }]);
    assert.deepEqual(lateInsert[2], []);
  });

  it('revalidates a frozen owner before enqueue and uses the existing dedupe constraint', async () => {
    const statements = [];
    const item = {
      type: 'leadgen',
      payload: { pageId: 'page-private-123', leadgenId: 'lead-private-1' },
      route: {
        tenantId: '00000000-0000-4000-8000-000000000011',
        connectionId: '00000000-0000-4000-8000-000000000010',
        platform: 'facebook',
        externalAccountId: 'page-private-123',
      },
    };
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{
            id: item.route.connectionId,
            tenant_id: item.route.tenantId,
            platform: item.route.platform,
            external_account_id: item.route.externalAccountId,
            status: 'active',
            capabilities: {},
          }] };
        }
        if (text.includes('INSERT INTO anvatrix.ai_inbound_jobs')) return { rows: [], rowCount: 0 };
        throw new Error(`unexpected query: ${text}`);
      },
      release() { statements.push('RELEASE'); },
    };

    const result = await ingest.processItem(item, { pool: { connect: async () => client } });

    assert.equal(result.status, 'handled');
    assert.equal(result.enqueued, false, 'a replay is a successful downstream no-op');
    assert.equal(statements[0], 'BEGIN');
    assert.match(statements[1], /id=\$1 AND tenant_id=\$2/);
    assert.match(statements[1], /FOR UPDATE/);
    assert.match(statements[2], /ON CONFLICT \(platform, external_id\) DO NOTHING/);
    assert.equal(statements[3], 'COMMIT');
    assert.equal(statements[4], 'RELEASE');
  });

  it('drops a frozen direct item if the locked connection switched to Page-linked auth', async () => {
    const statements = [];
    const item = {
      type: 'social',
      payload: {
        platform: 'instagram', accountId: 'IG-MODE-SWITCH', externalEventId: 'event-before-switch',
        kind: 'message', threadKey: 'dm:IG-U1', occurredAt: '2026-07-11T10:01:00.000Z',
        providerTimestampPresent: true,
      },
      route: {
        tenantId: 'tenant-a', connectionId: 'connection-a', platform: 'instagram',
        externalAccountId: 'IG-MODE-SWITCH', connectionCreatedAt: '2026-07-11T10:00:00.000Z',
        webhookAuthDomain: 'instagram_business',
      },
    };
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{
            id: 'connection-a', tenant_id: 'tenant-a', platform: 'instagram',
            external_account_id: 'IG-MODE-SWITCH', status: 'active',
            created_at: '2026-07-11T10:00:00.000Z',
            capabilities: { instagram_auth_variant: 'facebook_page' },
          }] };
        }
        throw new Error('a mode-switched item must not reach the inbound queue');
      },
      release() {},
    };

    const result = await ingest.processItem(item, {
      pool: { connect: async () => client },
      signatureCredential: 'instagram_business',
      requireFrozenAuthDomain: true,
    });

    assert.equal(result.status, 'webhook_auth_domain_mismatch');
    assert.equal(statements.some((sql) => sql.includes('INSERT INTO')), false);
    assert.match(statements[1], /FOR UPDATE/);
  });

  it('drops the frozen item atomically when an account transfer won before the row lock', async () => {
    const statements = [];
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) return { rows: [] };
        throw new Error('a stale frozen owner must not reach a downstream INSERT');
      },
      release() { statements.push('RELEASE'); },
    };
    const result = await ingest.processItem({
      type: 'leadgen',
      payload: { pageId: 'page-private-123', leadgenId: 'lead-after-transfer' },
      route: {
        tenantId: '00000000-0000-4000-8000-000000000011',
        connectionId: '00000000-0000-4000-8000-000000000010',
        platform: 'facebook',
        externalAccountId: 'page-private-123',
      },
    }, { pool: { connect: async () => client } });

    assert.equal(result.status, 'unknown_account');
    assert.deepEqual(statements.map((sql) => (
      sql.includes('FROM anvatrix.channel_connections') ? 'LOCK' : sql
    )), ['BEGIN', 'LOCK', 'COMMIT', 'RELEASE']);
  });

  it('rejects delayed prior-generation lead and social events for a newly claimed account', async () => {
    const createdAt = new Date('2026-07-11T12:00:00.000Z');
    const staleItems = [
      {
        type: 'leadgen',
        payload: {
          pageId: 'REASSIGNED', leadgenId: 'old-lead',
          createdTime: Math.floor((createdAt.getTime() - 60_000) / 1000),
        },
      },
      {
        type: 'social',
        payload: {
          platform: 'instagram', accountId: 'REASSIGNED', externalEventId: 'old-message',
          kind: 'message', threadKey: 'dm:old',
          occurredAt: new Date(createdAt.getTime() - 60_000).toISOString(),
          providerTimestampPresent: true,
        },
      },
    ];
    for (const item of staleItems) {
      const statements = [];
      const client = {
        async query(sql) {
          const text = String(sql);
          statements.push(text);
          if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
          if (text.includes('FROM anvatrix.channel_connections')) {
            return { rows: [{
              id: 'new-generation', tenant_id: 'tenant-b', platform: item.type === 'leadgen' ? 'facebook' : 'instagram',
              external_account_id: 'REASSIGNED', status: 'active', created_at: createdAt,
            }] };
          }
          throw new Error('a delayed tenant-A event must not enqueue under tenant B');
        },
        release() {},
      };
      // eslint-disable-next-line no-await-in-loop
      const result = await ingest.processCurrentItem(item, {
        pool: { connect: async () => client },
      });
      assert.equal(result.status, 'stale_generation');
      assert.equal(statements.some((sql) => sql.includes('INSERT INTO')), false);
      assert.match(statements[1], /FOR UPDATE/);
    }
  });

  it('holds the current inline owner lock through its downstream enqueue', async () => {
    const statements = [];
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{
            id: 'connection-current', tenant_id: 'tenant-current', platform: 'facebook',
            external_account_id: 'CURRENT', status: 'active',
            created_at: new Date('2026-07-11T10:00:00Z'),
          }] };
        }
        if (text.includes('INSERT INTO anvatrix.ai_inbound_jobs')) return { rows: [], rowCount: 1 };
        throw new Error(`unexpected inline atomic query: ${text}`);
      },
      release() { statements.push('RELEASE'); },
    };

    const result = await ingest.processLeadgen({
      pageId: 'CURRENT', leadgenId: 'current-lead',
      createdTime: Math.floor(new Date('2026-07-11T10:01:00Z').getTime() / 1000),
    }, {
      pool: { connect: async () => client },
      signatureCredential: 'shared_meta',
    });

    assert.equal(result.status, 'handled');
    assert.equal(result.conn.connectionId, 'connection-current');
    assert.equal(statements[0], 'BEGIN');
    assert.match(statements[1], /FOR UPDATE/);
    assert.match(statements[2], /INSERT INTO anvatrix\.ai_inbound_jobs/);
    assert.equal(statements[3], 'COMMIT');
    assert.equal(statements[4], 'RELEASE');
  });

  it('admits inline Instagram events only in the HMAC domain recorded by the connection', async () => {
    const cases = [
      { connectionAuth: 'facebook_page', credential: 'shared_meta', status: 'handled' },
      {
        connectionAuth: 'facebook_page', credential: 'instagram_business',
        status: 'webhook_auth_domain_mismatch',
      },
      { connectionAuth: 'instagram_business', credential: 'instagram_business', status: 'handled' },
      {
        connectionAuth: 'instagram_business', credential: 'shared_meta',
        status: 'webhook_auth_domain_mismatch',
      },
    ];
    for (const [index, entry] of cases.entries()) {
      let inserts = 0;
      const client = {
        async query(sql) {
          const text = String(sql);
          if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
          if (text.includes('FROM anvatrix.channel_connections')) {
            return { rows: [{
              id: `connection-inline-${index}`, tenant_id: 'tenant-inline', platform: 'instagram',
              external_account_id: 'IG-INLINE-DOMAIN', status: 'active',
              created_at: '2026-07-11T10:00:00.000Z',
              capabilities: { instagram_auth_variant: entry.connectionAuth },
            }] };
          }
          if (text.includes('INSERT INTO anvatrix.social_inbound_events')) {
            inserts += 1;
            return { rows: [], rowCount: 1 };
          }
          throw new Error(`unexpected inline auth-domain query: ${text}`);
        },
        release() {},
      };
      // eslint-disable-next-line no-await-in-loop
      const result = await ingest.processSocialEvent({
        platform: 'instagram', accountId: 'IG-INLINE-DOMAIN',
        externalEventId: `inline-auth-event-${index}`, kind: 'message', threadKey: 'dm:IG-U1',
        occurredAt: '2026-07-11T10:01:00.000Z', providerTimestampPresent: true,
      }, {
        pool: { connect: async () => client },
        signatureCredential: entry.credential,
      });
      assert.equal(result.status, entry.status);
      assert.equal(inserts, entry.status === 'handled' ? 1 : 0);
    }
  });

  it('quarantines an event whose provider timestamp is missing or unparseable', () => {
    const createdAt = new Date('2026-07-11T12:00:00.000Z');
    assert.equal(ingest.connectionGenerationDisposition({
      type: 'leadgen', payload: { pageId: 'P', leadgenId: 'L', createdTime: null },
    }, createdAt), 'timestamp_missing');
    assert.equal(ingest.connectionGenerationDisposition({
      type: 'social', payload: { platform: 'instagram', accountId: 'I', occurredAt: 'garbage' },
    }, createdAt), 'timestamp_missing');
    assert.equal(ingest.connectionGenerationDisposition({
      type: 'social',
      payload: {
        platform: 'instagram', accountId: 'I', occurredAt: createdAt.toISOString(),
      },
    }, createdAt), 'timestamp_missing', 'an occurredAt fallback without provenance is not trusted');
    assert.equal(ingest.connectionGenerationDisposition({
      type: 'leadgen',
      payload: {
        pageId: 'P', leadgenId: 'L',
        createdTime: Math.floor((createdAt.getTime() - 10_000) / 1000),
      },
    }, createdAt), 'current_generation',
    'the documented 15-second server-clock tolerance is preserved');
  });

  it('does not enqueue a current-owner item when its provider timestamp is absent', async () => {
    const statements = [];
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{
            id: 'connection-current', tenant_id: 'tenant-current', platform: 'facebook',
            external_account_id: 'CURRENT', status: 'active',
            created_at: new Date('2026-07-11T10:00:00Z'),
          }] };
        }
        throw new Error('timestamp-ambiguous delivery must not reach a downstream INSERT');
      },
      release() {},
    };

    const result = await ingest.processLeadgen({
      pageId: 'CURRENT', leadgenId: 'missing-time', createdTime: null,
    }, { pool: { connect: async () => client } });

    assert.equal(result.status, 'timestamp_missing');
    assert.equal(statements.some((sql) => sql.includes('INSERT INTO')), false);
    assert.match(statements[1], /FOR UPDATE/);
  });

  it('ack-drops a route that was unknown at receipt without querying a tenant queue', async () => {
    let queries = 0;
    const result = await ingest.processItem({
      type: 'social',
      payload: {
        platform: 'instagram', accountId: 'unknown-ig', externalEventId: 'evt',
        kind: 'message', threadKey: 'dm:1', occurredAt: new Date(0).toISOString(),
      },
      route: null,
    }, { queryable: { query: async () => { queries += 1; } } });

    assert.equal(result.status, 'unknown_account');
    assert.equal(queries, 0);
  });
});

function workerHarness(items, {
  attempts = 0,
  signatureCredential = 'shared_meta',
  payloadEnc = null,
} = {}) {
  const state = {
    id: '00000000-0000-4000-8000-000000000020',
    payload_enc: payloadEnc || spool.encodeEnvelope(items, signatureCredential),
    item_count: items.length,
    cursor: 0,
    status: 'pending',
    attempts,
    lease_token: null,
    last_error: null,
    delay_ms: null,
  };
  const claimSql = [];
  const client = {
    async query(sql) {
      const text = String(sql);
      if (text === 'BEGIN' || text === 'COMMIT' || text === 'ROLLBACK') return { rows: [] };
      if (text.includes('FOR UPDATE SKIP LOCKED')) {
        claimSql.push(text);
        const eligible = ['pending', 'error', 'processing'].includes(state.status);
        return { rows: eligible ? [{ ...state }] : [] };
      }
      if (text.includes("SET status='processing'")) {
        state.status = 'processing';
        state.lease_token = crypto.randomUUID();
        return { rows: [{ ...state }] };
      }
      throw new Error(`unexpected claim query: ${text}`);
    },
    release() {},
  };
  const pool = {
    connect: async () => client,
    async query(sql, params = []) {
      const text = String(sql);
      if (text.includes('SET cursor=$3,status=$4')) {
        if (params[1] !== state.lease_token || params[4] !== state.cursor) return { rowCount: 0 };
        state.cursor = params[2];
        state.status = params[3];
        state.attempts = 0;
        state.lease_token = null;
        state.last_error = null;
        return { rowCount: 1 };
      }
      if (text.includes('SET processing_started_at=now(),updated_at=now()')) {
        return { rowCount: params[1] === state.lease_token ? 1 : 0 };
      }
      if (text.includes("SET status='error',attempts=$3")) {
        if (params[1] !== state.lease_token) return { rowCount: 0 };
        state.status = 'error';
        state.attempts = params[2];
        state.delay_ms = params[3];
        state.last_error = params[4];
        state.lease_token = null;
        return { rowCount: 1 };
      }
      throw new Error(`unexpected pool query: ${text}`);
    },
  };
  return { state, pool, claimSql };
}

describe('bounded resumable Meta overflow worker', { concurrency: false }, () => {
  it('processes bounded chunks, persists its cursor, and claims with SKIP LOCKED', async () => {
    const items = [1, 2, 3].map((id) => ({ type: 'test', payload: { id } }));
    const harness = workerHarness(items);
    const seen = [];
    const processItem = async (item) => { seen.push(item.payload.id); };

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem, chunkSize: 2,
    }), 'continued');
    assert.equal(harness.state.cursor, 2);
    assert.equal(harness.state.status, 'pending');
    assert.deepEqual(seen, [1, 2]);

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem, chunkSize: 2,
    }), 'done');
    assert.equal(harness.state.cursor, 3);
    assert.equal(harness.state.status, 'done');
    assert.deepEqual(seen, [1, 2, 3]);
    assert.ok(harness.claimSql.every((sql) => /FOR UPDATE SKIP LOCKED/.test(sql)));
    assert.ok(harness.claimSql.every((sql) => /processing_started_at/.test(sql)));
  });

  it('passes the encrypted signing credential to every worker item', async () => {
    const harness = workerHarness([{ type: 'test', payload: { id: 1 } }], {
      signatureCredential: 'instagram_business',
    });
    let processOptions;

    const result = await sweeper.processOne({
      pool: harness.pool,
      processItem: async (_item, opts) => { processOptions = opts; },
    });

    assert.equal(result, 'done');
    assert.deepEqual(processOptions, {
      signatureCredential: 'instagram_business',
      requireFrozenAuthDomain: true,
    });
  });

  it('drains pre-direct v1 receipts as shared/Page and keeps them out of direct Instagram', async () => {
    const legacyItems = [{ type: 'test', payload: { id: 1 } }];
    const payloadEnc = encrypt(JSON.stringify({ version: 1, items: legacyItems }));
    const harness = workerHarness(legacyItems, { payloadEnc });
    let processOptions;

    assert.equal(await sweeper.processOne({
      pool: harness.pool,
      processItem: async (_item, opts) => { processOptions = opts; },
    }), 'done');
    assert.deepEqual(processOptions, {
      signatureCredential: 'shared_meta',
      requireFrozenAuthDomain: false,
    });

    const legacyDirectItem = {
      type: 'social',
      payload: {
        platform: 'instagram', accountId: 'IG-DIRECT-AFTER-V1', externalEventId: 'legacy-v1-event',
        kind: 'message', threadKey: 'dm:IG-U1', occurredAt: '2026-07-11T10:01:00.000Z',
        providerTimestampPresent: true,
      },
      route: {
        tenantId: 'tenant-direct', connectionId: 'connection-direct', platform: 'instagram',
        externalAccountId: 'IG-DIRECT-AFTER-V1',
      },
    };
    let inserts = 0;
    const client = {
      async query(sql) {
        const text = String(sql);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{
            id: 'connection-direct', tenant_id: 'tenant-direct', platform: 'instagram',
            external_account_id: 'IG-DIRECT-AFTER-V1', status: 'active',
            created_at: '2026-07-11T10:00:00.000Z',
            capabilities: { instagram_auth_variant: 'instagram_business' },
          }] };
        }
        if (text.includes('INSERT INTO')) {
          inserts += 1;
          return { rows: [], rowCount: 1 };
        }
        throw new Error(`unexpected legacy-v1 query: ${text}`);
      },
      release() {},
    };
    const decoded = spool.decodeEnvelope(encrypt(JSON.stringify({
      version: 1, items: [legacyDirectItem],
    })));
    const result = await ingest.processItem(decoded.items[0], {
      pool: { connect: async () => client },
      signatureCredential: decoded.signatureCredential,
      requireFrozenAuthDomain: decoded.version === 2,
    });
    assert.equal(result.status, 'webhook_auth_domain_mismatch');
    assert.equal(inserts, 0);
  });

  it('replays a whole unfinished chunk after a crash-like transient failure', async () => {
    const items = [1, 2].map((id) => ({ type: 'test', payload: { id } }));
    const harness = workerHarness(items);
    const seen = [];
    let failOnce = true;
    const processItem = async (item) => {
      seen.push(item.payload.id);
      if (item.payload.id === 2 && failOnce) {
        failOnce = false;
        throw new Error('temporary downstream outage');
      }
    };

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem, chunkSize: 2, maxAttempts: 3,
    }), 'error');
    assert.equal(harness.state.cursor, 0, 'cursor does not skip the partially processed chunk');
    assert.equal(harness.state.attempts, 1);
    assert.equal(harness.state.status, 'error');

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem, chunkSize: 2, maxAttempts: 3,
    }), 'done');
    assert.deepEqual(seen, [1, 2, 1, 2], 'downstream dedupe absorbs the safe replay');
    assert.equal(harness.state.cursor, 2);
  });

  it('keeps transient failures retrying durably and raises an operator alert threshold', async () => {
    assert.equal(sweeper.retryBackoffMs(1), 60_000);
    assert.equal(sweeper.retryBackoffMs(2), 120_000);
    assert.equal(sweeper.retryBackoffMs(30), 21_600_000);
    const harness = workerHarness([{ type: 'test', payload: { id: 1 } }]);
    const fail = async () => { throw new Error('transient DB failure'); };

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem: fail, maxAttempts: 2,
    }), 'error');
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.attempts, 1);
    assert.equal(harness.state.delay_ms, 60_000);

    assert.equal(await sweeper.processOne({
      pool: harness.pool, processItem: fail, maxAttempts: 2,
    }), 'error');
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.attempts, 2);
    assert.equal(harness.state.delay_ms, 120_000);
  });

  it('fences a stale worker from advancing a lease reclaimed by another process', async () => {
    const items = [{ type: 'test', payload: { id: 1 } }];
    const harness = workerHarness(items);
    const job = await sweeper.claimOne({ pool: harness.pool, leaseMs: 1000 });
    harness.state.lease_token = crypto.randomUUID();

    assert.equal(await sweeper.advanceCursor(job, 1, { pool: harness.pool }), false);
    assert.equal(harness.state.cursor, 0);
  });

  it('refreshes the lease before each effect and stops a reclaimed worker', async () => {
    const harness = workerHarness([{ type: 'test', payload: { id: 1 } }]);
    const originalQuery = harness.pool.query.bind(harness.pool);
    harness.pool.query = async (sql, params) => {
      if (String(sql).includes('SET processing_started_at=now(),updated_at=now()')) {
        return { rowCount: 0 };
      }
      return originalQuery(sql, params);
    };
    let effects = 0;

    const result = await sweeper.processOne({
      pool: harness.pool,
      processItem: async () => { effects += 1; },
    });

    assert.equal(result, 'lease_lost');
    assert.equal(effects, 0);
    assert.equal(harness.state.cursor, 0);
  });

  it('hard-caps operator-provided chunk and batch bounds', () => {
    assert.equal(sweeper.MAX_CHUNK_SIZE, 25);
    assert.equal(sweeper.MAX_BATCH_LIMIT, 5);
    assert.equal(sweeper.boundedPositiveInt(10_000, 25, sweeper.MAX_CHUNK_SIZE), 25);
    assert.equal(sweeper.boundedPositiveInt(-1, 25, sweeper.MAX_CHUNK_SIZE), 25);
  });

  it('prunes completed envelopes but retains unreviewed failure backlog', async () => {
    let call;
    const pool = {
      async query(sql, params) {
        call = { sql: String(sql), params };
        return { rows: [{ id: 'done-1' }] };
      },
    };

    const count = await sweeper.pruneTerminalRows({
      pool,
      doneRetentionMs: 60_000,
      cleanupBatchLimit: 2,
    });

    assert.equal(count, 1);
    assert.deepEqual(call.params, [60_000, 2]);
    assert.match(call.sql, /status='done'/);
    assert.doesNotMatch(call.sql, /status='dead'/);
    assert.match(call.sql, /LIMIT \$2 FOR UPDATE SKIP LOCKED/);
    assert.match(call.sql, /DELETE FROM anvatrix\.meta_webhook_spool/);
  });

  it('runs retention cleanup on its own cadence instead of every five-second tick', async () => {
    let cleanupCalls = 0;
    const claimClient = {
      async query(sql) {
        const text = String(sql);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(text)) return { rows: [] };
        if (text.includes('FOR UPDATE SKIP LOCKED')) return { rows: [] };
        throw new Error(`unexpected cleanup-cadence claim query: ${text}`);
      },
      release() {},
    };
    const pool = {
      connect: async () => claimClient,
      async query(sql) {
        const text = String(sql);
        if (text.includes('information_schema.columns')) return { rows: [readyRow()] };
        if (text.includes('DELETE FROM anvatrix.meta_webhook_spool')) {
          cleanupCalls += 1;
          return { rows: [] };
        }
        throw new Error(`unexpected cleanup-cadence query: ${text}`);
      },
    };

    await sweeper.tick({ pool, forceCleanup: true, batchLimit: 1 });
    await sweeper.tick({ pool, cleanupIntervalMs: 60 * 60 * 1000, batchLimit: 1 });
    assert.equal(cleanupCalls, 1);
  });

  it('keeps a missing migration explicit and does not try to claim work', async () => {
    let calls = 0;
    const pool = {
      async query() {
        calls += 1;
        return { rows: [{ ...readyRow(), table_name: null }] };
      },
      async connect() { throw new Error('must not claim without the migration'); },
    };

    assert.equal(await sweeper.tick({ pool, batchLimit: 1 }), 0);
    assert.equal(calls, 1);
  });
});
