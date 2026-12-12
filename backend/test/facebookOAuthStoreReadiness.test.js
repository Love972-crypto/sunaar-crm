'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const oauthStore = require('../src/services/facebookOAuthStore');

describe('facebookOAuthStore schema readiness', () => {
  const readyRow = {
    t: 'anvatrix.facebook_oauth_sessions',
    required_columns: 9,
    contract_columns: 9,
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

  it('requires the complete runtime columns, indexes, and constraints', async () => {
    let parameters;
    const queryable = {
      async query(_sql, params) {
        parameters = params;
        return { rows: [readyRow] };
      },
    };

    assert.equal(await oauthStore.tableReady(queryable), true);
    assert.deepEqual(parameters[0], [
      'id', 'tenant_id', 'user_id', 'desired_page_id', 'pages_enc', 'status', 'expires_at',
      'created_at', 'updated_at',
    ]);
  });

  it('rejects a name-only or partially migrated OAuth table', async () => {
    const queryable = {
      async query() {
        return {
          rows: [{
            ...readyRow,
            required_columns: 4,
            contract_columns: 2,
            expiry_index: null,
            has_status_check: false,
          }],
        };
      },
    };

    assert.equal(await oauthStore.tableReady(queryable), false);
  });

  it('exposes only ready results and never reopens an ambiguous processing result', async () => {
    const calls = [];
    const queryable = {
      async query(sql) {
        calls.push(String(sql));
        if (String(sql).includes('information_schema.columns')) {
          return { rows: [readyRow] };
        }
        return { rows: [] };
      },
    };

    assert.equal(await oauthStore.getReady('oauth-result-1234567890', queryable), null);
    assert.match(calls[1], /status = 'ready'/);
    assert.doesNotMatch(calls[1], /status = 'processing'/);
    assert.doesNotMatch(calls[1], /interval '5 minutes'/);
  });

  it('atomically claims only one ready result before provider mutations', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        calls.push({ sql: String(sql), params });
        if (String(sql).includes('information_schema.columns')) {
          return { rows: [readyRow] };
        }
        return {
          rows: [{
            id: 'oauth-result-1234567890',
            tenant_id: '00000000-0000-4000-8000-000000000001',
            user_id: '00000000-0000-4000-8000-000000000002',
            desired_page_id: null,
            pages_enc: null,
            expires_at: new Date(Date.now() + 60000),
          }],
        };
      },
    };

    const claimed = await oauthStore.claimReady({
      id: 'oauth-result-1234567890',
      tenantId: '00000000-0000-4000-8000-000000000001',
      userId: '00000000-0000-4000-8000-000000000002',
    }, queryable);

    assert.equal(claimed.id, 'oauth-result-1234567890');
    assert.deepEqual(claimed.pages, []);
    assert.match(calls[1].sql, /SET status='processing'/);
    assert.match(calls[1].sql, /status='ready'/);
    assert.doesNotMatch(calls[1].sql, /OR\s*\(status='processing'/);
    assert.doesNotMatch(calls[1].sql, /interval '5 minutes'/);
  });
});
