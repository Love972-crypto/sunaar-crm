'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const { adminPool } = require('../src/db');
const { config } = require('../src/config');
const channelConnections = require('../src/services/channelConnections');
const metaGraph = require('../src/services/metaGraph');
const sweeper = require('../src/jobs/leadgenSweeper');

const JOB = Object.freeze({
  id: '00000000-0000-4000-8000-000000000001',
  tenant_id: '00000000-0000-4000-8000-000000000002',
  connection_id: '00000000-0000-4000-8000-000000000003',
  platform: 'facebook',
  external_id: 'leadgen-1',
  page_id: 'page-1',
  form_id: 'form-1',
  ad_id: 'ad-1',
});

function setMaxAttempts(t, value) {
  const previous = config.leadgen.maxAttempts;
  config.leadgen.maxAttempts = value;
  t.after(() => { config.leadgen.maxAttempts = previous; });
}

function tokenEnvelopeFingerprint(value) {
  return crypto.createHash('md5').update(String(value), 'utf8').digest('hex');
}

function queueHarness({
  status = 'pending', attempts = 0, lastError = null, existingCustomerId = null,
  tokenReauthorized = false, tokenStatusResult = { ok: true, stale: false },
  lockedPageTokenEnc = 'locked-page-token-envelope-v1', reconnect = null,
} = {}) {
  const state = {
    ...JOB,
    status,
    attempts,
    customer_id: null,
    last_error: lastError,
    backoff_ms: null,
    token_reauthorized: tokenReauthorized,
  };
  const markCalls = [];
  const channelUpdates = [];
  const tokenStatusCalls = [];
  const generationRetries = [];
  const tokenFenceUpdates = [];
  const tokenFenceOrder = [];
  const claimSql = [];

  const claimClient = {
    async query(sql, params = []) {
      const text = String(sql);
      if (text === 'BEGIN' || text === 'COMMIT' || text === 'ROLLBACK') return { rows: [] };

      if (text.includes('FROM anvatrix.ai_inbound_jobs j') && text.includes('FOR UPDATE OF j')) {
        claimSql.push(text);
        let resolvedTokenReauthorized = state.token_reauthorized;
        if (reconnect) {
          const fingerprint = /^token:([0-9a-f]{32}):/.exec(String(state.last_error || ''));
          resolvedTokenReauthorized = reconnect.status === 'active'
            && (fingerprint
              ? reconnect.pageTokenEnc != null
                && tokenEnvelopeFingerprint(reconnect.pageTokenEnc) !== fingerprint[1]
              : reconnect.updatedAfterJob === true);
        }
        const tokenBlocked = state.status === 'error'
          && String(state.last_error || '').startsWith('token:');
        const eligible = state.status === 'pending'
          || (state.status === 'error' && (!tokenBlocked || resolvedTokenReauthorized));
        return {
          rows: eligible ? [{ ...state, token_reauthorized: resolvedTokenReauthorized }] : [],
        };
      }

      if (text.includes('SELECT customer_id FROM anvatrix.customer_sources')) {
        return { rows: existingCustomerId ? [{ customer_id: existingCustomerId }] : [] };
      }

      if (text.includes("SET status = 'processing'")) {
        state.status = 'processing';
        state.attempts = params[1] ? 1 : state.attempts + 1;
        if (params[1]) state.last_error = null;
        return { rows: [{ ...state }] };
      }

      if (text.includes("last_error = CASE WHEN $2 = 'done'")) {
        state.status = params[1];
        state.customer_id = params[2] || state.customer_id;
        if (state.status === 'done') state.last_error = null;
        return { rows: [], rowCount: 1 };
      }

      throw new Error(`unexpected claim query: ${text}`);
    },
    release() {},
  };

  async function poolQuery(sql, params = []) {
    const text = String(sql);
    if (text.includes('UPDATE anvatrix.channel_connections')) {
      channelUpdates.push({ sql: text, params });
      return { rows: [], rowCount: 1 };
    }
    if (text.includes('UPDATE anvatrix.ai_inbound_jobs')) {
      if (text.includes('attempts = 0') && text.includes("status = 'pending'")) {
        assert.equal(params[1], JOB.tenant_id);
        const call = { lastError: params[2], backoffMs: params[3] };
        generationRetries.push(call);
        state.status = 'pending';
        state.attempts = 0;
        state.last_error = call.lastError;
        state.backoff_ms = call.backoffMs;
        return { rows: [], rowCount: 1 };
      }
      const call = {
        status: params[1],
        lastError: params[2],
        customerId: params[3],
        backoffMs: params[4],
      };
      markCalls.push(call);
      state.status = call.status;
      state.last_error = call.lastError;
      state.customer_id = call.customerId || state.customer_id;
      state.backoff_ms = call.backoffMs;
      return { rows: [], rowCount: 1 };
    }
    throw new Error(`unexpected pool query: ${text}`);
  }

  const tokenFenceClient = {
    async query(sql, params = []) {
      const text = String(sql);
      assert.match(text, /UPDATE anvatrix\.ai_inbound_jobs/);
      assert.match(text, /status = 'error'/);
      assert.match(text, /last_error = 'token:' \|\| md5\(\$3::text\) \|\| ':' \|\| \$4/);
      assert.match(text, /tenant_id = \$2/);
      assert.match(text, /status = 'processing'/);
      assert.equal(params[0], JOB.id);
      assert.equal(params[1], JOB.tenant_id);
      assert.equal(params[2], lockedPageTokenEnc);
      assert.equal(typeof params[3], 'string');
      tokenFenceUpdates.push({ sql: text, params });
      tokenFenceOrder.push('job_token_blocked');
      state.status = 'error';
      state.last_error = `token:${tokenEnvelopeFingerprint(params[2])}:${params[3]}`;
      state.backoff_ms = 0;
      return { rows: [], rowCount: 1 };
    },
  };

  return {
    state,
    markCalls,
    channelUpdates,
    tokenStatusCalls,
    generationRetries,
    tokenFenceUpdates,
    tokenFenceOrder,
    tokenFenceClient,
    lockedPageTokenEnc,
    afterTokenFenceCommit: null,
    tokenStatusResult,
    claimSql,
    claimClient,
    poolQuery,
  };
}

function mockCommon(t, harness) {
  t.mock.method(adminPool, 'query', harness.poolQuery);
  t.mock.method(channelConnections, 'resolveByAccount', async () => ({
    tenantId: JOB.tenant_id,
    connectionId: JOB.connection_id,
    pageToken: 'page-token',
    status: 'active',
    tokenGeneration: 'opaque-token-generation',
  }));
  t.mock.method(channelConnections, 'markStatusByAccount', async (...args) => {
    harness.tokenStatusCalls.push(args);
    const options = args[4] || {};
    if (harness.tokenStatusResult.ok && typeof options.afterUpdate === 'function') {
      harness.tokenFenceOrder.push('connection_generation_fenced');
      await options.afterUpdate(harness.tokenFenceClient, {
        page_token_enc: harness.lockedPageTokenEnc,
      });
      harness.tokenFenceOrder.push('connection_and_job_committed');
      if (typeof harness.afterTokenFenceCommit === 'function') {
        await harness.afterTokenFenceCommit();
      }
    }
    return harness.tokenStatusResult;
  });
}

describe('leadgen sweeper retry state machine', { concurrency: false }, () => {
  it('pauses cleanly before claiming when the durable queue migration is absent', async (t) => {
    let connects = 0;
    t.mock.method(adminPool, 'query', async (sql) => {
      assert.match(String(sql), /to_regclass\('anvatrix\.ai_inbound_jobs'\)/);
      return {
        rows: [{
          table_name: null,
          required_columns: 0,
          connection_fk: false,
          delivery_unique: false,
          claim_index: false,
          connection_index: false,
        }],
      };
    });
    t.mock.method(adminPool, 'connect', async () => {
      connects += 1;
      throw new Error('claim must not start');
    });

    assert.equal(await sweeper.tick({ tenantId: JOB.tenant_id }), 0);
    assert.equal(connects, 0);
  });

  it('requires the ownership-frozen queue schema before Meta setup is ready', async () => {
    let requiredColumns;
    const ready = {
      async query(_sql, params) {
        requiredColumns = params[0];
        return { rows: [{
          table_name: 'anvatrix.ai_inbound_jobs',
          required_columns: 16,
          connection_fk: true,
          delivery_unique: true,
          claim_index: true,
          connection_index: true,
        }] };
      },
    };
    assert.equal(await sweeper.tableReady(ready), true);
    assert.ok(requiredColumns.includes('connection_id'));

    const partial = {
      query: async () => ({ rows: [{
        table_name: 'anvatrix.ai_inbound_jobs',
        required_columns: 15,
        connection_fk: false,
        delivery_unique: true,
        claim_index: true,
        connection_index: false,
      }] }),
    };
    assert.equal(await sweeper.tableReady(partial), false);
  });

  it('uses bounded exponential backoff and a dead terminal disposition', () => {
    assert.equal(sweeper.retryBackoffMs(1), 60_000);
    assert.equal(sweeper.retryBackoffMs(2), 120_000);
    assert.equal(sweeper.retryBackoffMs(5), 960_000);
    assert.equal(sweeper.retryBackoffMs(30), 21_600_000);
    assert.deepEqual(sweeper.retryDisposition(2, 3), { status: 'error', backoffMs: 120_000 });
    assert.deepEqual(sweeper.retryDisposition(3, 3), { status: 'dead', backoffMs: 0 });
  });

  it('reclaims transient Graph errors, counts the persisted attempt, and stops at maxAttempts', async (t) => {
    setMaxAttempts(t, 3);
    const harness = queueHarness();
    mockCommon(t, harness);
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => {
      graphCalls += 1;
      throw new Error('temporary Graph outage');
    });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.state.attempts, 1);
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.backoff_ms, 60_000);

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.state.attempts, 2);
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.backoff_ms, 120_000);

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.state.attempts, 3);
    assert.equal(harness.state.status, 'dead');
    assert.equal(harness.state.backoff_ms, 0);
    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'empty');
    assert.equal(graphCalls, 3, 'the configured maximum is exact; no fourth Graph call');
    assert.ok(harness.claimSql.every((sql) => sql.includes("j.status = 'error'")));
  });

  it('retries a transient create-transaction DB error and dead-letters the final failure', async (t) => {
    setMaxAttempts(t, 2);
    const harness = queueHarness();
    mockCommon(t, harness);
    const failingCreateClient = {
      async query(sql) {
        if (String(sql) === 'BEGIN') throw new Error('temporary DB outage');
        throw new Error(`unexpected create query: ${sql}`);
      },
      release() {},
    };
    const clients = [
      harness.claimClient,
      failingCreateClient,
      harness.claimClient,
      failingCreateClient,
    ];
    t.mock.method(adminPool, 'connect', async () => clients.shift());
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => {
      graphCalls += 1;
      return { fieldData: [{ name: 'email', values: ['lead@example.test'] }] };
    });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.attempts, 1);
    assert.equal(harness.state.backoff_ms, 60_000);

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.state.status, 'dead');
    assert.equal(harness.state.attempts, 2);
    assert.equal(graphCalls, 2);
    assert.equal(clients.length, 0);
  });

  it('blocks an expired Page token without retrying until a newer OAuth connection exists', async (t) => {
    setMaxAttempts(t, 5);
    const harness = queueHarness();
    mockCommon(t, harness);
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => {
      graphCalls += 1;
      throw new metaGraph.GraphError('token expired', {
        status: 401,
        code: 190,
        fbType: 'OAuthException',
      });
    });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.attempts, 1);
    assert.match(harness.state.last_error, /^token:[0-9a-f]{32}:token expired$/);
    assert.equal(harness.tokenStatusCalls.length, 1);
    assert.deepEqual(harness.tokenStatusCalls[0].slice(0, 4), [
      'facebook', JOB.page_id, 'token_expired', 'leadgen_token_expired:token expired',
    ]);
    const tokenFence = harness.tokenStatusCalls[0][4];
    assert.deepEqual({
      tenantId: tokenFence.tenantId,
      connectionId: tokenFence.connectionId,
      tokenGeneration: tokenFence.tokenGeneration,
    }, {
      tenantId: JOB.tenant_id,
      connectionId: JOB.connection_id,
      tokenGeneration: 'opaque-token-generation',
    });
    assert.equal(typeof tokenFence.afterUpdate, 'function');
    assert.equal(harness.tokenStatusCalls[0][5], adminPool);
    assert.deepEqual(harness.tokenFenceOrder, [
      'connection_generation_fenced',
      'job_token_blocked',
      'connection_and_job_committed',
    ]);
    assert.equal(harness.tokenFenceUpdates.length, 1);
    assert.equal(harness.markCalls.length, 0, 'no post-commit job update can overtake reconnect');
    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'empty');
    assert.equal(graphCalls, 1, 'a revoked token is not retried before reconnect');
  });

  it('orders the durable token block and releases by envelope generation instead of timestamps', async (t) => {
    setMaxAttempts(t, 5);
    const reconnect = {
      status: 'token_expired',
      pageTokenEnc: 'locked-page-token-envelope-v1',
      updatedAfterJob: false,
    };
    const harness = queueHarness({ reconnect });
    mockCommon(t, harness);
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    t.mock.method(metaGraph, 'fetchLead', async () => {
      throw new metaGraph.GraphError('token expired just before reconnect', {
        status: 401,
        code: 190,
        fbType: 'OAuthException',
      });
    });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.deepEqual(harness.tokenFenceOrder, [
      'connection_generation_fenced',
      'job_token_blocked',
      'connection_and_job_committed',
    ]);
    assert.equal(harness.markCalls.length, 0);
    assert.match(harness.state.last_error, /^token:[0-9a-f]{32}:/);

    reconnect.status = 'active';
    reconnect.updatedAfterJob = true;
    assert.equal(
      await sweeper.claimOne(JOB.tenant_id, 5),
      null,
      'a newer timestamp cannot release the same credential generation',
    );

    harness.tokenFenceOrder.push('oauth_reconnect');
    reconnect.pageTokenEnc = 'reconnected-page-token-envelope-v2';
    // Model a reconnect transaction that began before the blocker and wrote an older now().
    reconnect.updatedAfterJob = false;

    const reclaimed = await sweeper.claimOne(JOB.tenant_id, 5);
    assert.equal(reclaimed.status, 'processing');
    assert.equal(reclaimed.attempts, 1, 'reconnect resets the bounded token-error budget');
    assert.equal(reclaimed.last_error, null);
    assert.deepEqual(harness.tokenFenceOrder, [
      'connection_generation_fenced',
      'job_token_blocked',
      'connection_and_job_committed',
      'oauth_reconnect',
    ]);
    const claim = harness.claimSql.at(-1);
    assert.match(claim, /md5\(cc\.page_token_enc\) <> substring\(j\.last_error FROM 7 FOR 32\)/);
    assert.match(claim, /COALESCE\(j\.last_error, ''\) ~ '\^token:\[0-9a-f\]\{32\}:'/);
    assert.match(claim, /COALESCE\(j\.last_error, ''\) !~ '\^token:\[0-9a-f\]\{32\}:'/);
    assert.match(claim, /cc\.updated_at > j\.updated_at/);
  });

  it('retries a final-attempt code-190 when OAuth already replaced the token generation', async (t) => {
    setMaxAttempts(t, 1);
    const harness = queueHarness({ tokenStatusResult: { ok: false, stale: true } });
    mockCommon(t, harness);
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    t.mock.method(metaGraph, 'fetchLead', async () => {
      throw new metaGraph.GraphError('old token expired', {
        status: 401,
        code: 190,
        fbType: 'OAuthException',
      });
    });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'error');
    assert.equal(harness.tokenStatusCalls.length, 1);
    assert.equal(harness.state.status, 'pending');
    assert.equal(harness.state.attempts, 0, 'the superseded credential does not consume the new budget');
    assert.doesNotMatch(harness.state.last_error, /^token:/);
    assert.match(harness.state.last_error, /^token_generation_changed:/);
    assert.equal(harness.state.backoff_ms, 60_000);
    assert.equal(harness.generationRetries.length, 1);
  });

  it('does not call Graph for another queued lead once the connection is already token-expired', async (t) => {
    setMaxAttempts(t, 5);
    const harness = queueHarness();
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    t.mock.method(adminPool, 'query', harness.poolQuery);
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: JOB.tenant_id,
      connectionId: JOB.connection_id,
      pageToken: 'expired-page-token',
      status: 'token_expired',
    }));
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => { graphCalls += 1; });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.equal(harness.state.status, 'error');
    assert.match(harness.state.last_error, /^token: /);
    assert.equal(graphCalls, 0);
    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'empty');
  });

  it('releases a token-blocked job only after reconnect and resets its bounded retry budget', async (t) => {
    const reconnect = {
      status: 'active',
      pageTokenEnc: 'historical-row-token-envelope',
      updatedAfterJob: false,
    };
    const harness = queueHarness({
      status: 'error',
      attempts: 5,
      lastError: 'token: legacy token expired',
      reconnect,
    });
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);

    assert.equal(await sweeper.claimOne(JOB.tenant_id, 5), null);
    assert.equal(harness.state.status, 'error');
    assert.equal(harness.state.attempts, 5);

    reconnect.updatedAfterJob = true;
    const job = await sweeper.claimOne(JOB.tenant_id, 5);
    assert.equal(job.terminal, false);
    assert.equal(job.status, 'processing');
    assert.equal(job.attempts, 1);
    assert.equal(job.last_error, null);
    assert.equal(harness.state.status, 'processing');
    assert.match(harness.claimSql.at(-1), /j\.connection_id/);
    assert.match(harness.claimSql.at(-1), /cc\.id = j\.connection_id/);
  });

  it('keeps a definitely missing Page connection terminal without calling Graph', async (t) => {
    setMaxAttempts(t, 5);
    const harness = queueHarness();
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    t.mock.method(adminPool, 'query', harness.poolQuery);
    t.mock.method(channelConnections, 'resolveByAccount', async () => null);
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => { graphCalls += 1; });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.equal(harness.state.status, 'dead');
    assert.equal(harness.state.attempts, 1);
    assert.match(harness.state.last_error, /no active connection/);
    assert.equal(graphCalls, 0);
  });

  it('dead-letters a queued lead when the Page is now owned by another tenant', async (t) => {
    setMaxAttempts(t, 5);
    const harness = queueHarness();
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);
    t.mock.method(adminPool, 'query', harness.poolQuery);
    t.mock.method(channelConnections, 'resolveByAccount', async () => ({
      tenantId: '00000000-0000-4000-8000-000000000099',
      connectionId: '00000000-0000-4000-8000-000000000098',
      pageToken: 'new-owner-token',
      status: 'active',
    }));
    let graphCalls = 0;
    t.mock.method(metaGraph, 'fetchLead', async () => { graphCalls += 1; });

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.equal(harness.state.status, 'dead');
    assert.match(harness.state.last_error, /^ownership_changed:/);
    assert.equal(graphCalls, 0, 'the new tenant token must never fetch the old queued lead');
  });

  it('revalidates the frozen connection in the create transaction after Graph fetch', async (t) => {
    setMaxAttempts(t, 5);
    const harness = queueHarness();
    mockCommon(t, harness);
    const ownershipLostClient = {
      async query(sql) {
        const text = String(sql);
        if (text === 'BEGIN'
            || text === 'SET LOCAL search_path = anvatrix, public'
            || text === 'ROLLBACK') return { rows: [] };
        if (text.includes('pg_advisory_xact_lock')) return { rows: [{}] };
        if (text.includes('FROM anvatrix.channel_connections')) return { rows: [] };
        throw new Error(`unexpected ownership query: ${text}`);
      },
      release() {},
    };
    const clients = [harness.claimClient, ownershipLostClient];
    t.mock.method(adminPool, 'connect', async () => clients.shift());
    t.mock.method(metaGraph, 'fetchLead', async () => ({
      fieldData: [{ name: 'email', values: ['old-owner@example.test'] }],
    }));

    assert.equal(await sweeper.processOne({ tenantId: JOB.tenant_id }), 'handled');
    assert.equal(harness.state.status, 'dead');
    assert.match(harness.state.last_error, /^ownership_changed:/);
    assert.equal(clients.length, 0);
  });

  it('reconciles an exhausted retry from customer_sources without a duplicate customer insert', async (t) => {
    const customerId = '00000000-0000-4000-8000-000000000099';
    const harness = queueHarness({ status: 'error', attempts: 3, existingCustomerId: customerId });
    t.mock.method(adminPool, 'connect', async () => harness.claimClient);

    const job = await sweeper.claimOne(JOB.tenant_id, 3);
    assert.equal(job.terminal, true);
    assert.equal(job.status, 'done');
    assert.equal(job.customer_id, customerId);
    assert.equal(job.attempts, 3, 'reconciliation does not consume another provider attempt');
    assert.equal(harness.state.status, 'done');
  });

  it('createLead treats the durable source row as the retry idempotency key', async () => {
    const customerId = '00000000-0000-4000-8000-000000000099';
    const statements = [];
    const client = {
      async query(sql) {
        const text = String(sql);
        statements.push(text);
        if (text.includes('FROM anvatrix.channel_connections')) {
          return { rows: [{ '?column?': 1 }] };
        }
        if (text.includes('SELECT customer_id FROM anvatrix.customer_sources')) {
          return { rows: [{ customer_id: customerId }] };
        }
        return { rows: [] };
      },
    };

    const result = await sweeper.createLead(client, {
      tenantId: JOB.tenant_id,
      connectionId: JOB.connection_id,
      leadgenId: JOB.external_id,
      adId: JOB.ad_id,
      formId: JOB.form_id,
      pageId: JOB.page_id,
      mapped: { name: 'Existing lead' },
    });

    assert.deepEqual(result, { customerId, inserted: false, skipped: true });
    assert.equal(statements[0], 'BEGIN');
    assert.equal(
      statements[1],
      'SET LOCAL search_path = anvatrix, public',
      'background lead creation must expose pg_trgm similarity() before any dedup query',
    );
    assert.equal(
      statements.some((sql) => /INSERT INTO anvatrix\.customers/.test(sql)),
      false,
      'a retry after an uncertain commit cannot insert a second customer',
    );
  });
});
