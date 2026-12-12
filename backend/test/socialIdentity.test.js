'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const socialIdentity = require('../src/services/socialIdentity');
const socialRouter = require('../src/routes/social');

const TENANT = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const THREAD = '33333333-3333-4333-8333-333333333333';
const IDENTITY = '44444444-4444-4444-8444-444444444444';
const CUSTOMER = '55555555-5555-4555-8555-555555555555';

function event(overrides = {}) {
  return {
    tenant_id: TENANT,
    platform: 'instagram',
    event_kind: 'message',
    account_external_id: 'IG-ACCOUNT-1',
    actor_external_id: 'IGSID-1',
    recipient_external_id: 'IG-ACCOUNT-1',
    payload: {
      direction: 'inbound', messagingSurface: true, identityId: 'IGSID-1',
    },
    ...overrides,
  };
}

describe('social identity profile enrichment', () => {
  it('hydrates an inbound messaging identity outside materialization', async () => {
    const queries = [];
    const enriched = await socialIdentity.enrichEventProfile(event(), {
      queryable: {
        async query(sql, params) {
          queries.push({ sql, params });
          return { rows: [] };
        },
      },
      resolveConnection: async () => ({
        tenantId: TENANT,
        externalAccountId: 'IG-ACCOUNT-1',
        status: 'active',
        pageToken: 'secret-page-token',
      }),
      fetchProfile: async (platform, externalId, token) => {
        assert.equal(platform, 'instagram');
        assert.equal(externalId, 'IGSID-1');
        assert.equal(token, 'secret-page-token');
        return {
          id: externalId,
          displayName: 'Asha Rao',
          username: 'asha',
          avatarUrl: 'https://cdn.example/avatar.jpg',
          isVerified: true,
        };
      },
      now: () => new Date('2026-07-11T10:00:00.000Z'),
    });

    assert.match(queries[0].sql, /WHERE tenant_id=\$1 AND platform=\$2 AND external_user_id=\$3/);
    assert.deepEqual(queries[0].params, [TENANT, 'instagram', 'IGSID-1']);
    assert.equal(enriched.actorName, 'Asha Rao');
    assert.equal(enriched.actorUsername, 'asha');
    assert.equal(enriched.actorAvatarUrl, 'https://cdn.example/avatar.jpg');
    assert.deepEqual(enriched.profileMetadata, {
      provider_profile_fetched_at: '2026-07-11T10:00:00.000Z',
      provider_profile_id: 'IGSID-1',
      provider_profile_verified: true,
    });
  });

  it('never calls the profile API for a public comment without messaging consent', async () => {
    const original = event({
      event_kind: 'comment',
      payload: { direction: 'inbound', messagingSurface: false, identityId: 'IGSID-COMMENT' },
    });
    const enriched = await socialIdentity.enrichEventProfile(original, {
      queryable: { query: async () => { throw new Error('must not query'); } },
      resolveConnection: async () => { throw new Error('must not resolve'); },
      fetchProfile: async () => { throw new Error('must not fetch'); },
    });
    assert.equal(enriched, original.payload);
  });

  it('does not amplify a history import with an extra profile request', async () => {
    const original = event({
      payload: {
        direction: 'inbound', messagingSurface: true, identityId: 'IGSID-HISTORY',
        skipProfileEnrichment: true, historyBackfill: true,
      },
    });
    const enriched = await socialIdentity.enrichEventProfile(original, {
      queryable: { query: async () => { throw new Error('must not query'); } },
      resolveConnection: async () => { throw new Error('must not resolve'); },
      fetchProfile: async () => { throw new Error('must not fetch'); },
    });
    assert.equal(enriched, original.payload);
  });

  it('honors the persisted refresh timestamp instead of fetching on every DM', async () => {
    let resolved = false;
    const enriched = await socialIdentity.enrichEventProfile(event({
      actor_external_id: 'IGSID-FRESH',
      payload: { direction: 'inbound', messagingSurface: true, identityId: 'IGSID-FRESH' },
    }), {
      queryable: { query: async () => ({ rows: [{
        metadata: { provider_profile_fetched_at: '2026-07-11T09:30:00.000Z' },
      }] }) },
      resolveConnection: async () => { resolved = true; return null; },
      now: () => new Date('2026-07-11T10:00:00.000Z'),
    });
    assert.equal(resolved, false);
    assert.equal(enriched.actorName, undefined);
  });

  it('persists provider fields after materialization without renaming a manually linked customer', async () => {
    let call;
    const result = await socialIdentity.persistEnrichedProfile(event(), {
      direction: 'inbound',
      messagingSurface: true,
      identityId: 'IGSID-1',
      actorName: 'Asha Rao',
      actorUsername: 'asha',
      actorAvatarUrl: 'https://cdn.example/avatar.jpg',
      profileMetadata: {
        provider_profile_fetched_at: '2026-07-11T10:00:00.000Z',
        provider_profile_id: 'IGSID-1',
        provider_profile_verified: false,
      },
    }, {
      queryable: {
        async query(sql, params) {
          call = { sql, params };
          return { rows: [{ identity_updated: true, customer_updated: false }] };
        },
      },
    });
    assert.deepEqual(result, { identityUpdated: true, customerUpdated: false });
    assert.match(call.sql, /metadata->>'linked_from' IS NULL/);
    assert.deepEqual(call.params.slice(0, 3), [TENANT, 'instagram', 'IGSID-1']);
    assert.equal(call.params[3], 'Asha Rao');
    assert.equal(call.params[8], 'instagram_dm');
  });
});

function fakeLinkPool({ identityCustomerId = null, threadCustomerId = null } = {}) {
  const calls = [];
  let released = false;
  let sourceReads = 0;
  const threadRow = {
    id: THREAD,
    platform: 'facebook',
    identity_id: IDENTITY,
    customer_id: threadCustomerId,
    identity_customer_id: identityCustomerId,
    external_user_id: 'PSID-1',
    context: { account_external_id: 'PAGE-1' },
  };
  const client = {
    async query(sql, params = []) {
      const statement = String(sql).trim();
      calls.push({ sql: statement, params });
      if (['BEGIN', 'COMMIT', 'ROLLBACK'].includes(statement)) return { rows: [], rowCount: 0 };
      if (statement.includes('FROM anvatrix.social_threads t')
          && statement.includes('JOIN anvatrix.social_identities i')) {
        return { rows: [threadRow], rowCount: 1 };
      }
      if (statement.includes('pg_advisory_xact_lock')) return { rows: [{}], rowCount: 1 };
      if (statement.includes('FROM anvatrix.customers c')) {
        return { rows: [{ id: CUSTOMER, name: 'Existing customer' }], rowCount: 1 };
      }
      if (statement.startsWith('SELECT id FROM anvatrix.social_threads')) {
        return { rows: [], rowCount: 0 };
      }
      if (statement.startsWith('SELECT id,customer_id FROM anvatrix.customer_sources')) {
        sourceReads += 1;
        return sourceReads === 1
          ? { rows: [], rowCount: 0 }
          : { rows: [{ id: 'source-1', customer_id: CUSTOMER }], rowCount: 1 };
      }
      if (statement.startsWith('UPDATE anvatrix.customer_sources')) return { rows: [], rowCount: 1 };
      if (statement.startsWith('INSERT INTO anvatrix.customer_sources')) return { rows: [], rowCount: 1 };
      if (statement.startsWith('UPDATE anvatrix.social_identities')) {
        return { rows: [{ id: IDENTITY }], rowCount: 1 };
      }
      if (statement.startsWith('UPDATE anvatrix.social_threads')) {
        return { rows: [{ id: THREAD }, { id: 'thread-2' }], rowCount: 2 };
      }
      throw new Error(`unexpected query: ${statement}`);
    },
    release() { released = true; },
  };
  return {
    calls,
    get released() { return released; },
    connect: async () => client,
  };
}

describe('social identity CRM linking', () => {
  it('mounts the link mutation behind auth, IP policy, CRM membership, and row scope', () => {
    const layer = socialRouter.stack.find(
      (item) => item.route && item.route.path === '/inbox/:threadId/link-customer',
    );
    assert.ok(layer);
    assert.equal(layer.route.methods.post, true);
    assert.deepEqual(layer.route.stack.slice(0, 4).map((item) => item.name), [
      'authRequired', 'ipGate', 'requireSocialOperator', 'applyScope',
    ]);
  });

  it('atomically links identity + all threads and creates the dedupe source key', async () => {
    const pool = fakeLinkPool();
    const result = await socialIdentity.linkThreadToCustomer({
      tenantId: TENANT,
      userId: USER,
      threadId: THREAD,
      customerId: CUSTOMER,
      scope: { kind: 'own', userId: USER, branchId: null },
      pool,
    });

    assert.equal(result.linked, true);
    assert.equal(result.linked_threads, 2);
    assert.equal(result.source_created, true);
    assert.equal(pool.released, true);
    assert.equal(pool.calls.at(-1).sql, 'COMMIT');
    const advisory = pool.calls.find((call) => call.sql.includes('pg_advisory_xact_lock'));
    assert.deepEqual(advisory.params, [`${TENANT}:facebook:lead:PSID-1`]);
    const threadReads = pool.calls.filter((call) => call.sql.includes('FROM anvatrix.social_threads t'));
    assert.equal(threadReads.length, 2);
    assert.ok(threadReads.every((call) => call.sql.includes('c.assigned_agent_id')));
    assert.ok(threadReads.every((call) => call.params[0] === TENANT));
    const sourceInsert = pool.calls.find((call) => call.sql.startsWith('INSERT INTO anvatrix.customer_sources'));
    assert.deepEqual(sourceInsert.params.slice(0, 4), [TENANT, CUSTOMER, 'facebook_message', 'PSID-1']);
    assert.equal(JSON.parse(sourceInsert.params[4]).linked_by_user_id, USER);
  });

  it('rolls back instead of overwriting an identity linked to another customer', async () => {
    const pool = fakeLinkPool({
      identityCustomerId: '66666666-6666-4666-8666-666666666666',
    });
    await assert.rejects(
      () => socialIdentity.linkThreadToCustomer({
        tenantId: TENANT,
        userId: USER,
        threadId: THREAD,
        customerId: CUSTOMER,
        scope: { kind: 'all', userId: USER, branchId: null },
        pool,
      }),
      (error) => error instanceof socialIdentity.SocialIdentityLinkError
        && error.code === 'social_identity_already_linked'
        && error.status === 409,
    );
    assert.equal(pool.calls.at(-1).sql, 'ROLLBACK');
    assert.equal(pool.calls.some((call) => call.sql.startsWith('UPDATE anvatrix.social_identities')), false);
    assert.equal(pool.released, true);
  });
});
