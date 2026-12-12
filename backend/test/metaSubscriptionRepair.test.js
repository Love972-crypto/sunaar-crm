'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const repair = require('../src/services/metaSubscriptionRepair');
const metaGraph = require('../src/services/metaGraph');
const socialRoutes = require('../src/routes/social');

const NOW = new Date('2026-07-11T12:00:00.000Z');
const TENANT = '11111111-1111-4111-8111-111111111111';
const CONNECTION = '22222222-2222-4222-8222-222222222222';

function claim(overrides = {}) {
  return {
    id: CONNECTION,
    tenantId: TENANT,
    platform: 'facebook',
    accountId: 'PAGE1',
    owner: 'worker-1',
    state: {
      v: 1,
      status: 'running',
      attempts: 0,
      lease_owner: 'worker-1',
      lease_until: '2026-07-11T12:02:00.000Z',
    },
    ...overrides,
  };
}

function processHarness({ unlockOwned = true } = {}) {
  const calls = [];
  let releaseError = null;
  const client = {
    async query(sql, params = []) {
      const text = String(sql).replace(/\s+/g, ' ').trim();
      calls.push({ sql: text, params });
      if (text.includes('pg_advisory_unlock')) {
        return { rows: [{ pg_advisory_unlock: unlockOwned }], rowCount: 1 };
      }
      if (text.includes('pg_try_advisory_lock')) {
        return { rows: [{ locked: true }], rowCount: 1 };
      }
      if (text.startsWith('UPDATE anvatrix.channel_connections')) {
        return { rows: [], rowCount: 1 };
      }
      throw new Error(`unexpected query: ${text}`);
    },
    release(error) {
      releaseError = error || null;
      calls.push({ sql: 'release', params: [] });
    },
  };
  return {
    calls,
    client,
    pool: { connect: async () => client },
    get releaseError() { return releaseError; },
    update() {
      return calls.find((call) => call.sql.startsWith('UPDATE anvatrix.channel_connections'));
    },
  };
}

function baseDependencies(extra = {}) {
  return {
    loadActiveContext: async () => ({
      pageToken: 'page-token',
      tokenGeneration: 'opaque-token-generation',
    }),
    markStatusByAccount: async (...args) => {
      if (typeof args[4].afterUpdate === 'function') {
        await args[4].afterUpdate(args[5]);
      }
      return { ok: true, stale: false };
    },
    ...extra,
  };
}

describe('Meta subscription requirements and durable lease', () => {
  it('shares one canonical required-field contract with OAuth readiness', () => {
    assert.equal(
      socialRoutes.FACEBOOK_SUBSCRIBED_FIELDS,
      repair.FACEBOOK_SUBSCRIBED_FIELDS,
    );
    assert.equal(
      socialRoutes.INSTAGRAM_SUBSCRIBED_FIELDS,
      repair.INSTAGRAM_SUBSCRIBED_FIELDS,
    );
    assert.ok(repair.FACEBOOK_SUBSCRIBED_FIELDS.includes('leadgen'));
    assert.ok(repair.FACEBOOK_SUBSCRIBED_FIELDS.includes('message_reactions'));
    assert.equal(
      repair.INSTAGRAM_SUBSCRIBED_FIELDS,
      metaGraph.INSTAGRAM_PAGE_SUBSCRIBED_FIELDS,
    );
    assert.deepEqual(repair.INSTAGRAM_SUBSCRIBED_FIELDS, ['messages']);
    assert.ok(repair.INSTAGRAM_APP_WEBHOOK_FIELDS.includes('live_comments'));
    assert.ok(repair.INSTAGRAM_APP_WEBHOOK_FIELDS.includes('mentions'));
    assert.equal(repair.INSTAGRAM_SUBSCRIBED_FIELDS.includes('messaging_seen'), false);
    assert.equal(repair.INSTAGRAM_SUBSCRIBED_FIELDS.includes('comments'), false);
    assert.deepEqual(repair.INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS, ['comments', 'messages']);
    assert.deepEqual(
      repair.requiredFields('instagram', 'instagram_business'),
      ['comments', 'messages'],
    );
  });

  it('claims only active token-bearing rows with SKIP LOCKED and a durable lease', async () => {
    let call;
    const queryable = {
      async query(sql, params) {
        call = { sql: String(sql), params };
        return { rows: [{
          id: CONNECTION,
          tenant_id: TENANT,
          platform: 'facebook',
          external_account_id: 'PAGE1',
          subscription_repair: claim().state,
        }] };
      },
    };
    const out = await repair.claimOne({
      tenantId: TENANT,
      queryable,
      now: NOW,
      owner: 'worker-fixed',
      leaseMs: 90000,
    });
    assert.match(call.sql, /c\.status='active' AND c\.page_token_enc IS NOT NULL/);
    assert.match(call.sql, /FOR UPDATE OF c SKIP LOCKED/);
    assert.match(call.sql, /subscription_repair,lease_until/);
    assert.match(call.sql, /'lease_owner',\$1::text/);
    assert.match(call.sql, /'lease_until',\$3::text/);
    assert.doesNotMatch(call.sql, /linked_instagram_id|platform='facebook'.*EXISTS/s);
    assert.doesNotMatch(call.sql, /status IN \('active','token_expired'\)/);
    assert.equal(call.params[0], 'worker-fixed');
    assert.equal(call.params[2], '2026-07-11T12:01:30.000Z');
    assert.equal(out.platform, 'facebook');
    assert.equal(out.accountId, 'PAGE1');
    assert.equal(out.subscriptionAccountId, 'PAGE1');
  });

  it('carries the linked Facebook Page id when claiming Instagram repair work', async () => {
    const queryable = {
      async query() {
        return { rows: [{
          id: CONNECTION,
          tenant_id: TENANT,
          platform: 'instagram',
          external_account_id: 'IG1',
          fb_page_id: null,
          linked_facebook_page_id: 'PAGE1',
          subscription_repair: claim({ platform: 'instagram' }).state,
        }] };
      },
    };
    const out = await repair.claimOne({
      queryable,
      now: NOW,
      owner: 'worker-fixed',
    });
    assert.equal(out.platform, 'instagram');
    assert.equal(out.accountId, 'IG1');
    assert.equal(out.subscriptionAccountId, 'PAGE1');
  });

  it('claims a direct Instagram account as its own subscription target', async () => {
    const queryable = {
      async query() {
        return { rows: [{
          id: CONNECTION,
          tenant_id: TENANT,
          platform: 'instagram',
          external_account_id: 'IG1',
          instagram_auth_variant: 'instagram_business',
          subscription_repair: claim({ platform: 'instagram' }).state,
        }] };
      },
    };
    const out = await repair.claimOne({ queryable, now: NOW, owner: 'worker-fixed' });
    assert.equal(out.authVariant, 'instagram_business');
    assert.equal(out.subscriptionAccountId, 'IG1');
  });

  it('publishes no lease owner, retry cursor, account id, or provider error text', () => {
    assert.deepEqual(repair.publicStatus({
      status: 'retry',
      last_checked_at: NOW.toISOString(),
      last_error_code: 'provider_unavailable',
      lease_owner: 'secret-worker',
      lease_until: 'secret-time',
      account_external_id: 'SECRET-PAGE',
      raw_error: 'SECRET-PROVIDER-TEXT',
    }), {
      status: 'retry',
      last_checked_at: NOW.toISOString(),
      blocker: 'provider_unavailable',
    });
  });

  it('resets every OAuth reconnect to an immediately due durable repair', () => {
    assert.deepEqual(repair.scheduledState(NOW), {
      v: 1,
      status: 'scheduled',
      attempts: 0,
      lease_owner: null,
      lease_until: null,
      last_checked_at: null,
      next_attempt_at: NOW.toISOString(),
      last_error_code: null,
    });
  });
});

describe('Meta subscription provider repair', () => {
  it('destroys the checked-out client when unlock proves session ownership was lost', async () => {
    const harness = processHarness({ unlockOwned: false });
    let failure = null;

    await assert.rejects(
      repair.processClaim(claim(), {
        sessionPool: harness.pool,
        now: () => NOW,
        healthyCheckMs: 3600000,
        dependencies: baseDependencies({
          fetchSubscribedFields: async () => [...repair.FACEBOOK_SUBSCRIBED_FIELDS],
        }),
      }),
      (error) => {
        failure = error;
        return error && error.code === 'meta_advisory_unlock_not_owned';
      },
    );

    assert.equal(harness.releaseError, failure);
  });

  it('uses one read-back and no mutation when Facebook is already healthy', async () => {
    const harness = processHarness();
    let reads = 0;
    let subscribes = 0;
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      healthyCheckMs: 3600000,
      dependencies: baseDependencies({
        fetchSubscribedFields: async () => {
          reads += 1;
          return [...repair.FACEBOOK_SUBSCRIBED_FIELDS, 'extra_provider_field'];
        },
        subscribePageFields: async () => { subscribes += 1; },
      }),
    });
    assert.equal(outcome, 'healthy');
    assert.equal(reads, 1);
    assert.equal(subscribes, 0);
    const update = harness.update();
    assert.ok(update);
    assert.match(update.sql, /last_synced_at=now\(\)/);
    const state = JSON.parse(update.params[6]);
    assert.equal(state.status, 'healthy');
    assert.equal(state.next_attempt_at, '2026-07-11T13:00:00.000Z');
    const lockKeys = harness.calls
      .filter((item) => item.sql.includes('pg_try_advisory_lock'))
      .map((item) => item.params[0]);
    assert.deepEqual(lockKeys, ['meta:account:facebook:PAGE1']);
  });

  it('repairs missing fields and proves the provider read-back before clearing readiness', async () => {
    const harness = processHarness();
    const reads = [
      ['comments'],
      ['comments', ...repair.FACEBOOK_SUBSCRIBED_FIELDS],
    ];
    let requested = null;
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        fetchSubscribedFields: async () => reads.shift(),
        subscribePageFields: async (_pageId, _token, fields) => { requested = fields; },
      }),
    });
    assert.equal(outcome, 'healthy');
    assert.equal(reads.length, 0, 'read before and after the repair mutation');
    assert.deepEqual(
      requested,
      repair.normalizedFields(['comments', ...repair.FACEBOOK_SUBSCRIBED_FIELDS]),
    );
    assert.deepEqual(
      JSON.parse(harness.update().params[5]),
      repair.normalizedFields(['comments', ...repair.FACEBOOK_SUBSCRIBED_FIELDS]),
    );
  });

  it('repairs Instagram through the linked Facebook Page subscription edge', async () => {
    const harness = processHarness();
    const igClaim = claim({
      platform: 'instagram',
      accountId: 'IG1',
      subscriptionAccountId: 'PAGE1',
    });
    const reads = [
      ['leadgen'],
      ['leadgen', ...repair.INSTAGRAM_SUBSCRIBED_FIELDS],
    ];
    const fetchTargets = [];
    let requested = null;
    const outcome = await repair.processClaim(igClaim, {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        loadActiveContext: async () => ({
          pageToken: 'page-token',
          row: { capabilities: { facebook_page_id: 'PAGE1' } },
        }),
        fetchSubscribedFields: async (accountId, tokenValue, options) => {
          fetchTargets.push(accountId);
          // The Page edge lists per-app fields itself; the direct-only
          // fallback contract must never leak into page-linked repairs.
          assert.equal(options, undefined);
          return reads.shift();
        },
        subscribeInstagramFields: async (accountId, token, fields) => {
          requested = { accountId, token, fields };
        },
      }),
    });
    assert.equal(outcome, 'healthy');
    assert.deepEqual(requested, {
      accountId: 'PAGE1',
      token: 'page-token',
      fields: repair.normalizedFields(['leadgen', ...repair.INSTAGRAM_SUBSCRIBED_FIELDS]),
    });
    assert.deepEqual(fetchTargets, ['PAGE1', 'PAGE1']);
    const lockKeys = harness.calls
      .filter((item) => item.sql.includes('pg_try_advisory_lock'))
      .map((item) => item.params[0]);
    assert.deepEqual(lockKeys, [
      'meta:account:facebook:PAGE1',
      'meta:account:instagram:IG1',
    ]);
  });

  it('repairs direct Instagram on graph.instagram.com semantics without a Facebook lock', async () => {
    const harness = processHarness();
    const igClaim = claim({
      platform: 'instagram',
      accountId: 'IG1',
      subscriptionAccountId: 'IG1',
      authVariant: 'instagram_business',
    });
    const reads = [[], ['comments', 'messages']];
    const fetches = [];
    let subscribed = null;
    const outcome = await repair.processClaim(igClaim, {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        loadActiveContext: async () => ({
          pageToken: 'ig-token',
          row: { capabilities: {
            instagram_auth_variant: 'instagram_business',
            token_refreshed_at: NOW.toISOString(),
            token_expires_at: '2026-09-01T12:00:00.000Z',
          } },
        }),
        fetchSubscribedFields: async (accountId, tokenValue, options) => {
          fetches.push({ accountId, tokenValue, options });
          return reads.shift();
        },
        subscribeInstagramBusinessFields: async (accountId, tokenValue, fields) => {
          subscribed = { accountId, tokenValue, fields };
        },
      }),
    });
    assert.equal(outcome, 'healthy');
    assert.deepEqual(subscribed, {
      accountId: 'IG1', tokenValue: 'ig-token', fields: ['comments', 'messages'],
    });
    assert.equal(fetches.length, 2);
    for (const call of fetches) {
      assert.equal(call.options.authVariant, 'instagram_business');
      assert.deepEqual(call.options.fallbackFields, ['comments', 'messages']);
    }
    const lockKeys = harness.calls
      .filter((item) => item.sql.includes('pg_try_advisory_lock'))
      .map((item) => item.params[0]);
    assert.deepEqual(lockKeys, ['meta:account:instagram:IG1']);
  });

  it('rotates a due direct token before proving subscriptions', async () => {
    const harness = processHarness();
    const igClaim = claim({
      platform: 'instagram',
      accountId: 'IG1',
      subscriptionAccountId: 'IG1',
      authVariant: 'instagram_business',
    });
    const context = {
      pageToken: 'old-token',
      row: { capabilities: {
        instagram_auth_variant: 'instagram_business',
        token_refreshed_at: '2026-06-01T12:00:00.000Z',
        token_expires_at: '2026-07-12T12:00:00.000Z',
      } },
    };
    let rotation = null;
    const outcome = await repair.processClaim(igClaim, {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        loadActiveContext: async () => context,
        refreshInstagramLongLivedToken: async (value) => {
          assert.equal(value, 'old-token');
          return { accessToken: 'rotated-token', expiresIn: 5184000 };
        },
        rotateInstagramDirectToken: async (tenantId, accountId, values, queryable) => {
          rotation = { tenantId, accountId, values, queryable };
        },
        fetchSubscribedFields: async (_accountId, tokenValue) => {
          assert.equal(tokenValue, 'rotated-token');
          return ['comments', 'messages'];
        },
      }),
    });
    assert.equal(outcome, 'healthy');
    assert.equal(rotation.tenantId, TENANT);
    assert.equal(rotation.accountId, 'IG1');
    assert.equal(rotation.values.accessToken, 'rotated-token');
    assert.equal(rotation.values.connectionId, CONNECTION);
    assert.equal(rotation.queryable, harness.client);
    assert.equal(context.pageToken, 'rotated-token');
  });

  it('never falls back to the Instagram id when the linked Facebook Page is missing', async () => {
    const harness = processHarness();
    let fetchTarget = null;
    let subscribeTarget = null;
    const outcome = await repair.processClaim(claim({
      platform: 'instagram',
      accountId: 'IG1',
      subscriptionAccountId: null,
    }), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        loadActiveContext: async () => ({ pageToken: 'page-token', row: {} }),
        fetchSubscribedFields: async (target) => { fetchTarget = target; return []; },
        subscribeInstagramFields: async (target) => { subscribeTarget = target; },
      }),
    });
    assert.equal(outcome, 'retry');
    assert.equal(fetchTarget, null);
    assert.equal(subscribeTarget, null);
    assert.equal(harness.update().params[7], 'instagram_subscription_repair_failed');
  });

  it('keeps an incomplete provider state retryable with bounded backoff and honest fields', async () => {
    const harness = processHarness();
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        fetchSubscribedFields: async () => ['messages'],
        subscribePageFields: async () => true,
      }),
    });
    assert.equal(outcome, 'retry');
    const update = harness.update();
    const state = JSON.parse(update.params[6]);
    assert.equal(state.status, 'retry');
    assert.equal(state.attempts, 1);
    assert.equal(state.next_attempt_at, '2026-07-11T12:01:00.000Z');
    assert.equal(state.last_error_code, 'subscriptions_incomplete');
    assert.match(update.params[7], /^facebook_subscription_incomplete:/);
    assert.deepEqual(JSON.parse(update.params[5]), ['messages']);
  });

  it('does not mistake a permission OAuthException for an expired token', async () => {
    const harness = processHarness();
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        fetchSubscribedFields: async () => {
          throw new metaGraph.GraphError('permission denied', {
            status: 403, code: 10, fbType: 'OAuthException',
          });
        },
      }),
    });
    assert.equal(outcome, 'retry');
    const update = harness.update();
    assert.doesNotMatch(update.sql, /SET status='token_expired'/);
    assert.equal(update.params[7], 'facebook_subscription_permission_missing');
    assert.equal(JSON.parse(update.params[6]).last_error_code, 'permission_missing');
  });

  it('blocks an actually expired token only through the exact token-generation fence', async () => {
    const harness = processHarness();
    let markCall = null;
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        markStatusByAccount: async (...args) => {
          markCall = args;
          await args[4].afterUpdate(args[5]);
          return { ok: true, stale: false };
        },
        fetchSubscribedFields: async () => {
          throw new metaGraph.GraphError('expired', {
            status: 401, code: 190, fbType: 'OAuthException',
          });
        },
      }),
    });
    assert.equal(outcome, 'blocked_token');
    assert.deepEqual(markCall.slice(0, 4), [
      'facebook', 'PAGE1', 'token_expired', 'subscription_repair_token_expired',
    ]);
    assert.equal(markCall[4].tenantId, TENANT);
    assert.equal(markCall[4].connectionId, CONNECTION);
    assert.equal(markCall[4].tokenGeneration, 'opaque-token-generation');
    assert.equal(typeof markCall[4].afterUpdate, 'function');
    assert.equal(markCall[5], harness.client);
    const update = harness.update();
    assert.doesNotMatch(update.sql, /SET status='token_expired'/);
    assert.match(update.sql, /AND status='token_expired'/);
    assert.equal(JSON.parse(update.params[5]).status, 'blocked_token');
  });

  it('keeps subscription repair retryable when code-190 belongs to a replaced token', async () => {
    const harness = processHarness();
    let markCall = null;
    const outcome = await repair.processClaim(claim(), {
      sessionPool: harness.pool,
      now: () => NOW,
      dependencies: baseDependencies({
        markStatusByAccount: async (...args) => {
          markCall = args;
          return { ok: false, stale: true };
        },
        fetchSubscribedFields: async () => {
          throw new metaGraph.GraphError('old token expired', {
            status: 401, code: 190, fbType: 'OAuthException',
          });
        },
      }),
    });

    assert.equal(outcome, 'retry');
    assert.equal(markCall[4].tokenGeneration, 'opaque-token-generation');
    const update = harness.update();
    assert.doesNotMatch(update.sql, /SET status='token_expired'/);
    const state = JSON.parse(update.params[6]);
    assert.equal(state.status, 'retry');
    assert.equal(state.last_error_code, 'token_generation_changed');
    assert.equal(state.next_attempt_at, '2026-07-11T12:01:00.000Z');
    assert.equal(update.params[7], null);
  });

  it('loads only the selected platform generation', async () => {
    let resolves = 0;
    const client = {
      async query(sql) {
        const text = String(sql);
        if (text.includes('SELECT id,tenant_id,platform')) {
          return { rows: [{
            id: CONNECTION,
            tenant_id: TENANT,
            platform: 'facebook',
            external_account_id: 'PAGE1',
            fb_page_id: 'PAGE1',
            capabilities: { subscription_repair: { lease_owner: 'worker-1' } },
          }] };
        }
        throw new Error(`unexpected query: ${text}`);
      },
    };
    const context = await repair.loadActiveContext(client, claim(), {
      resolveConnection: async () => {
        resolves += 1;
        return {
          connectionId: CONNECTION,
           tenantId: TENANT,
           status: 'active',
           pageToken: 'page-token',
           tokenGeneration: 'opaque-token-generation',
         };
      },
    });
    assert.equal(context.pageToken, 'page-token');
    assert.equal(context.tokenGeneration, 'opaque-token-generation');
    assert.equal(resolves, 1);
  });
});
