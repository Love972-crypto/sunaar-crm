'use strict';

process.env.DB_ENCRYPTION_KEY = process.env.DB_ENCRYPTION_KEY || '22'.repeat(32);

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const channelConnections = require('../src/services/channelConnections');
const { decrypt, encrypt } = require('../src/services/encrypt');

describe('channelConnections readiness contracts', () => {
  it('accepts the base webhook-routing schema without newer Connect-page columns', async () => {
    let parameters;
    const queryable = {
      async query(_sql, params) {
        parameters = params;
        return { rows: [{ t: 'anvatrix.channel_connections', required_columns: 6 }] };
      },
    };

    assert.equal(await channelConnections.routingTableReady(queryable), true);
    assert.deepEqual(parameters[0], [
      'id', 'tenant_id', 'platform', 'external_account_id', 'page_token_enc', 'status',
    ]);
  });

  it('rejects an incomplete base webhook-routing schema', async () => {
    const missingTable = { query: async () => ({ rows: [{ t: null, required_columns: 0 }] }) };
    const missingColumn = {
      query: async () => ({
        rows: [{ t: 'anvatrix.channel_connections', required_columns: 5 }],
      }),
    };

    assert.equal(await channelConnections.routingTableReady(missingTable), false);
    assert.equal(await channelConnections.routingTableReady(missingColumn), false);
  });

  it('keeps tenant-admin readiness strict when only routing columns are present', async () => {
    const baseOnly = {
      query: async () => ({
        rows: [{
          t: 'anvatrix.channel_connections',
          required_columns: 6,
          account_unique: 'anvatrix.ux_channel_conn_platform_account',
          active_unique: 'anvatrix.ux_channel_conn_one_active_per_tenant_platform',
        }],
      }),
    };

    assert.equal(await channelConnections.tableReady(baseOnly), false);
  });

  it('resolves a direct Instagram connection with only safe auth capabilities', async () => {
    const token = 'direct-instagram-token';
    let selectSql = '';
    const queryable = {
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          return {
            rows: [{
              t: 'anvatrix.channel_connections',
              required_columns: params[0].length,
            }],
          };
        }
        selectSql = statement;
        return {
          rows: [{
            id: '00000000-0000-4000-8000-000000000002',
            tenant_id: '00000000-0000-4000-8000-000000000001',
            platform: 'instagram',
            external_account_id: '178900000000001',
            page_token_enc: encrypt(token),
            status: 'active',
            capabilities: {
              instagram_auth_variant: 'instagram_business',
              token_expires_at: '2026-09-01T00:00:00.000Z',
              token_refreshed_at: '2026-07-15T00:00:00.000Z',
              meta_user_ref: 'must-not-leak',
              history_backfill: { state: 'running' },
            },
          }],
        };
      },
    };

    const resolved = await channelConnections.resolveByAccount(
      'instagram', '178900000000001', queryable,
    );
    assert.equal(resolved.pageToken, token);
    assert.equal(resolved.authVariant, 'instagram_business');
    assert.equal(typeof resolved.tokenGeneration, 'string');
    assert.equal(Object.keys(resolved).includes('tokenGeneration'), false);
    assert.equal(JSON.stringify(resolved).includes('tokenGeneration'), false);
    assert.deepEqual(resolved.capabilities, {
      instagram_auth_variant: 'instagram_business',
      token_expires_at: '2026-09-01T00:00:00.000Z',
      token_refreshed_at: '2026-07-15T00:00:00.000Z',
    });
    assert.match(selectSql, /COALESCE\(to_jsonb\(c\)->'capabilities'/);
    assert.doesNotMatch(selectSql, /c\.capabilities(?:\s|,)/,
      'routing remains compatible with the historical six-column schema');
  });

  it('exposes the linked Page id for a page-backed Instagram connection', async () => {
    const token = 'page-linked-instagram-token';
    const queryable = {
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          return {
            rows: [{
              t: 'anvatrix.channel_connections',
              required_columns: params[0].length,
            }],
          };
        }
        return {
          rows: [{
            id: '00000000-0000-4000-8000-000000000003',
            tenant_id: '00000000-0000-4000-8000-000000000001',
            platform: 'instagram',
            external_account_id: '178900000000002',
            page_token_enc: encrypt(token),
            status: 'active',
            capabilities: {
              instagram_auth_variant: 'facebook_page',
              facebook_page_id: '104755231510001',
              page_tasks: ['MESSAGING'],
              meta_user_ref: 'must-not-leak',
              history_backfill: { state: 'running' },
            },
          }],
        };
      },
    };

    const resolved = await channelConnections.resolveByAccount(
      'instagram', '178900000000002', queryable,
    );
    // The page-backed /messages edge is rooted at the linked Page id, so the
    // resolved shape must carry it — while every unsafe key stays filtered.
    assert.deepEqual(resolved.capabilities, {
      instagram_auth_variant: 'facebook_page',
      facebook_page_id: '104755231510001',
    });
    assert.equal(resolved.authVariant, 'facebook_page');
  });

  it('defaults untagged Instagram routing rows to the legacy Page auth mode', async () => {
    const queryable = {
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          return {
            rows: [{
              t: 'anvatrix.channel_connections',
              required_columns: params[0].length,
            }],
          };
        }
        return {
          rows: [{
            id: '00000000-0000-4000-8000-000000000002',
            tenant_id: '00000000-0000-4000-8000-000000000001',
            platform: 'instagram',
            external_account_id: '178900000000001',
            page_token_enc: null,
            status: 'token_expired',
            capabilities: {},
          }],
        };
      },
    };
    const resolved = await channelConnections.resolveByAccount(
      'instagram', '178900000000001', queryable,
    );
    assert.equal(resolved.authVariant, 'facebook_page');
    assert.deepEqual(resolved.capabilities, {
      instagram_auth_variant: 'facebook_page',
    });
  });
});

describe('channelConnections independent Meta ownership', () => {
  function fakeQueryable(handler) {
    const calls = [];
    return {
      calls,
      async query(sql, params) {
        const statement = String(sql).trim();
        calls.push(statement);
        return handler(statement, params);
      },
    };
  }

  async function resolveGeneration(row) {
    const queryable = {
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          return {
            rows: [{
              t: 'anvatrix.channel_connections',
              required_columns: params[0].length,
            }],
          };
        }
        return { rows: [{ ...row }], rowCount: 1 };
      },
    };
    return channelConnections.resolveByAccount(
      row.platform, row.external_account_id, queryable,
    );
  }

  function statusFencePool(currentRow) {
    const state = {
      row: { ...currentRow },
      updateCalls: 0,
      statements: [],
      released: false,
    };
    const client = {
      async query(sql, params = []) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        state.statements.push(statement);
        if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(statement)) {
          return { rows: [], rowCount: 0 };
        }
        if (statement.startsWith('SELECT id,tenant_id,platform,external_account_id,page_token_enc')) {
          const matches = state.row.status === 'active'
            && state.row.tenant_id === params[0]
            && state.row.id === params[1]
            && state.row.platform === params[2]
            && state.row.external_account_id === params[3];
          return { rows: matches ? [{ ...state.row }] : [], rowCount: matches ? 1 : 0 };
        }
        if (statement.startsWith('UPDATE anvatrix.channel_connections')) {
          state.updateCalls += 1;
          const matches = state.row.status === 'active'
            && state.row.tenant_id === params[0]
            && state.row.id === params[1]
            && state.row.platform === params[2]
            && state.row.external_account_id === params[3]
            && state.row.page_token_enc === params[6];
          if (!matches) return { rows: [], rowCount: 0 };
          state.row.status = params[4];
          state.row.last_error = params[5];
          return { rows: [{ id: state.row.id }], rowCount: 1 };
        }
        throw new Error(`unexpected transaction query: ${statement}`);
      },
      release() {
        state.released = true;
      },
    };
    return {
      state,
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        if (!statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          throw new Error(`unexpected pool query: ${statement}`);
        }
        return { rows: [{
          t: 'anvatrix.channel_connections',
          required_columns: params[0].length,
          account_unique: 'anvatrix.ux_channel_conn_platform_account',
          active_unique: 'anvatrix.ux_channel_conn_one_active_per_tenant_platform',
        }] };
      },
      async connect() {
        return client;
      },
    };
  }

  const facebook = {
    pageId: '1234567890',
    pageName: 'Page',
    pageToken: null,
    connectedBy: null,
    scopes: [],
    capabilities: {},
  };
  const instagram = {
    businessId: '9876543210',
    username: 'account',
    pageToken: null,
    connectedBy: null,
    scopes: [],
    subscribedFields: [],
    capabilities: {},
    lastError: null,
  };

  it('saves Facebook without reading or mutating Instagram', async () => {
    const queryable = fakeQueryable((sql) => {
      if (sql.includes("VALUES ($1, 'facebook'")) return { rowCount: 1, rows: [] };
      throw new Error(`unexpected query: ${sql}`);
    });

    const result = await channelConnections.upsertFacebook(
      '00000000-0000-4000-8000-000000000001',
      facebook,
      queryable,
    );

    assert.deepEqual(result, { ok: true });
    assert.equal(queryable.calls.length, 1);
    assert.match(queryable.calls[0], /VALUES \(\$1, 'facebook'/);
    assert.doesNotMatch(queryable.calls[0], /platform='instagram'/);
  });

  it('saves Instagram without reading or mutating Facebook', async () => {
    let parameters;
    const queryable = fakeQueryable((sql, params) => {
      parameters = params;
      if (sql.includes("VALUES ($1, 'instagram'")) return { rowCount: 1, rows: [] };
      throw new Error(`unexpected query: ${sql}`);
    });

    const result = await channelConnections.upsertInstagram(
      '00000000-0000-4000-8000-000000000001',
      instagram,
      queryable,
    );

    assert.deepEqual(result, { ok: true });
    assert.equal(queryable.calls.length, 1);
    assert.match(queryable.calls[0], /VALUES \(\$1, 'instagram'/);
    assert.doesNotMatch(queryable.calls[0], /platform='facebook'/);
    assert.equal(JSON.parse(parameters[7]).instagram_auth_variant, 'facebook_page');
  });

  it('persists the explicit direct auth mode and removes stale Page metadata on reconnect', async () => {
    let statement;
    let parameters;
    const queryable = {
      async query(sql, params) {
        statement = String(sql).replace(/\s+/g, ' ').trim();
        parameters = params;
        return { rowCount: 1, rows: [] };
      },
    };
    const result = await channelConnections.upsertInstagram(
      '00000000-0000-4000-8000-000000000001',
      {
        ...instagram,
        capabilities: {
          instagram_auth_variant: 'instagram_business',
          token_expires_at: '2026-09-01T00:00:00.000Z',
        },
      },
      queryable,
    );
    assert.deepEqual(result, { ok: true });
    assert.equal(JSON.parse(parameters[7]).instagram_auth_variant, 'instagram_business');
    assert.match(statement, /EXCLUDED\.capabilities->>'instagram_auth_variant'/);
    assert.match(statement, /- 'facebook_page_id' - 'facebook_page_name'/);
    assert.match(statement, /IS DISTINCT FROM 'instagram_business'/);
    assert.match(statement, /- 'history_backfill'/,
      'changing auth domains atomically discards cursors from the previous Graph host');
    assert.match(statement, /- 'token_expires_at'/,
      'a later legacy reconnect also removes stale direct-token lifecycle metadata');
  });

  it('rotates only a generation-matched direct Instagram token and expiry', async () => {
    const connectionId = '00000000-0000-4000-8000-000000000002';
    let statement;
    let parameters;
    const queryable = {
      async query(sql, params) {
        statement = String(sql).replace(/\s+/g, ' ').trim();
        parameters = params;
        return { rowCount: 1, rows: [{ id: connectionId }] };
      },
    };
    const result = await channelConnections.rotateInstagramDirectToken(
      '00000000-0000-4000-8000-000000000001',
      '178900000000001',
      {
        accessToken: 'rotated-instagram-token',
        expiresAt: '2026-09-01T00:00:00Z',
        refreshedAt: '2026-07-15T12:00:00Z',
        connectionId,
      },
      queryable,
    );
    assert.deepEqual(result, { ok: true, connectionId });
    assert.notEqual(parameters[2], 'rotated-instagram-token');
    assert.equal(decrypt(parameters[2]), 'rotated-instagram-token');
    assert.equal(parameters[3], '2026-09-01T00:00:00.000Z');
    assert.equal(parameters[4], '2026-07-15T12:00:00.000Z');
    assert.equal(parameters[5], connectionId);
    assert.match(statement, /capabilities->>'instagram_auth_variant'='instagram_business'/);
    assert.match(statement, /\(\$6::uuid IS NULL OR id=\$6::uuid\)/);
  });

  it('marks token expiry only for the exact resolved connection generation', async () => {
    const row = {
      id: '00000000-0000-4000-8000-000000000002',
      tenant_id: '00000000-0000-4000-8000-000000000001',
      platform: 'facebook',
      external_account_id: '1234567890',
      page_token_enc: encrypt('current-facebook-page-token'),
      status: 'active',
      capabilities: {},
    };
    const resolved = await resolveGeneration(row);
    const pool = statusFencePool(row);
    let callbackSnapshot = null;

    const result = await channelConnections.markStatusByAccount(
      row.platform,
      row.external_account_id,
      'token_expired',
      'Meta code 190',
      {
        tenantId: resolved.tenantId,
        connectionId: resolved.connectionId,
        tokenGeneration: resolved.tokenGeneration,
        afterUpdate: async (_client, lockedRow) => {
          callbackSnapshot = {
            lockedToken: lockedRow.page_token_enc,
            status: pool.state.row.status,
          };
        },
      },
      pool,
    );

    assert.deepEqual(result, { ok: true, stale: false });
    assert.equal(pool.state.row.status, 'token_expired');
    assert.equal(pool.state.row.last_error, 'Meta code 190');
    assert.equal(pool.state.updateCalls, 1);
    assert.deepEqual(callbackSnapshot, {
      lockedToken: row.page_token_enc,
      status: 'token_expired',
    });
    assert.equal(pool.state.released, true);
    assert.ok(pool.state.statements.includes('BEGIN'));
    assert.ok(pool.state.statements.includes('COMMIT'));
    const update = pool.state.statements.find((statement) => (
      statement.startsWith('UPDATE anvatrix.channel_connections')
    ));
    assert.match(update, /tenant_id=\$1 AND id=\$2 AND platform=\$3/);
    assert.match(update, /page_token_enc=\$7/);
  });

  it('ignores stale code 190 after a same-tenant reconnect, even with the same plaintext token', async () => {
    const oldRow = {
      id: '00000000-0000-4000-8000-000000000002',
      tenant_id: '00000000-0000-4000-8000-000000000001',
      platform: 'instagram',
      external_account_id: '178900000000001',
      page_token_enc: encrypt('same-instagram-token'),
      status: 'active',
      capabilities: { instagram_auth_variant: 'instagram_business' },
    };
    const staleResolved = await resolveGeneration(oldRow);
    const reconnectedRow = {
      ...oldRow,
      page_token_enc: encrypt('same-instagram-token'),
    };
    assert.notEqual(reconnectedRow.page_token_enc, oldRow.page_token_enc,
      'a reconnect must create a new encrypted generation');
    const pool = statusFencePool(reconnectedRow);

    const result = await channelConnections.markStatusByAccount(
      oldRow.platform,
      oldRow.external_account_id,
      'token_expired',
      'stale Meta code 190',
      {
        tenantId: staleResolved.tenantId,
        connectionId: staleResolved.connectionId,
        tokenGeneration: staleResolved.tokenGeneration,
      },
      pool,
    );

    assert.deepEqual(result, { ok: false, stale: true });
    assert.equal(pool.state.row.status, 'active');
    assert.equal(pool.state.updateCalls, 0);
    assert.ok(pool.state.statements.includes('COMMIT'));
  });

  it('ignores stale code 190 after the account is reclaimed by another tenant', async () => {
    const oldRow = {
      id: '00000000-0000-4000-8000-000000000002',
      tenant_id: '00000000-0000-4000-8000-000000000001',
      platform: 'facebook',
      external_account_id: '1234567890',
      page_token_enc: encrypt('old-tenant-page-token'),
      status: 'active',
      capabilities: {},
    };
    const staleResolved = await resolveGeneration(oldRow);
    const transferredRow = {
      ...oldRow,
      id: '00000000-0000-4000-8000-000000000099',
      tenant_id: '00000000-0000-4000-8000-000000000088',
      page_token_enc: encrypt('new-tenant-page-token'),
    };
    const pool = statusFencePool(transferredRow);

    const result = await channelConnections.markStatusByAccount(
      oldRow.platform,
      oldRow.external_account_id,
      'token_expired',
      'stale Meta code 190',
      {
        tenantId: staleResolved.tenantId,
        connectionId: staleResolved.connectionId,
        tokenGeneration: staleResolved.tokenGeneration,
      },
      pool,
    );

    assert.deepEqual(result, { ok: false, stale: true });
    assert.equal(pool.state.row.status, 'active');
    assert.equal(pool.state.updateCalls, 0);
    assert.ok(pool.state.statements.includes('COMMIT'));
  });

  it('tombstones active/token-expired disconnect routing keys so another tenant can claim', async () => {
    const disconnectCalls = [];
    const queryable = {
      async query(sql, params) {
        const statement = String(sql).replace(/\s+/g, ' ').trim();
        disconnectCalls.push(statement);
        if (statement.startsWith("SELECT to_regclass('anvatrix.channel_connections')")) {
          return { rows: [{
            t: 'anvatrix.channel_connections',
            required_columns: params[0].length,
            account_unique: 'anvatrix.ux_channel_conn_platform_account',
            active_unique: 'anvatrix.ux_channel_conn_one_active_per_tenant_platform',
          }] };
        }
        if (statement.startsWith('UPDATE anvatrix.channel_connections')) {
          return { rows: [{ external_account_id: facebook.pageId }], rowCount: 1 };
        }
        throw new Error(`unexpected query: ${statement}`);
      },
    };
    await channelConnections.disconnect(
      '00000000-0000-4000-8000-000000000001', 'facebook', queryable,
    );
    assert.match(disconnectCalls[1], /external_account_id='revoked:' \|\| id::text/);
    assert.match(disconnectCalls[1], /status IN \('active','token_expired'\)/);

    const queryableForClaim = fakeQueryable((sql) => {
      if (sql.includes("VALUES ($1, 'facebook'")) return { rowCount: 1, rows: [] };
      throw new Error(`unexpected query: ${sql}`);
    });
    const claimed = await channelConnections.upsertFacebook(
      '00000000-0000-4000-8000-000000000099',
      facebook,
      queryableForClaim,
    );
    assert.deepEqual(claimed, { ok: true });
    assert.match(queryableForClaim.calls[0], /external_account_id=\$2/);
  });

  it('keeps same-channel replacement protection for each independent save', async () => {
    for (const [platform, values, save] of [
      ['facebook', facebook, channelConnections.upsertFacebook],
      ['instagram', instagram, channelConnections.upsertInstagram],
    ]) {
      const queryable = fakeQueryable(() => ({ rowCount: 1, rows: [] }));
      const result = await save(
        '00000000-0000-4000-8000-000000000001', values, queryable,
      );
      assert.deepEqual(result, { ok: true });
      assert.match(queryable.calls[0], new RegExp(`platform='${platform}'`));
      assert.match(queryable.calls[0], /status IN \('active','token_expired'\)/);
      assert.match(queryable.calls[0], /page_token_enc=NULL/);
      assert.match(queryable.calls[0], /external_account_id='revoked:' \|\| id::text/);
    }
  });
});
