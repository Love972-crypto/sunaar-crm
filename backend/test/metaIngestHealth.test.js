'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const metaIngestHealth = require('../src/services/metaIngestHealth');

const TENANT_ID = '11111111-1111-4111-8111-111111111111';
const FB_CONNECTION_ID = '22222222-2222-4222-8222-222222222222';
const IG_CONNECTION_ID = '33333333-3333-4333-8333-333333333333';
const OLD_CONNECTION_ID = '44444444-4444-4444-8444-444444444444';

describe('Meta ingest queue health', () => {
  it('returns only sanitized current-generation lead and social counts', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        calls.push({ text, params });
        if (text.includes('FROM anvatrix.ai_inbound_jobs j')) {
          return { rows: [{
            pending: '2', retrying: '3', blocked: '1', failed: '4', retryable: '3',
          }] };
        }
        if (text.includes('FROM anvatrix.social_inbound_events e')) {
          return { rows: [{
            pending: 1, retrying: 2, blocked: 0, failed: 1, retryable: 1,
          }] };
        }
        throw new Error(`unexpected query: ${text}`);
      },
    };

    const out = await metaIngestHealth.getHealth(TENANT_ID, queryable);
    assert.deepEqual(out, {
      available: true,
      needs_action: true,
      lead: { pending: 2, retrying: 3, blocked: 1, failed: 4, retryable: 3 },
      social: { pending: 1, retrying: 2, blocked: 0, failed: 1, retryable: 1 },
      total: { pending: 3, retrying: 5, blocked: 1, failed: 5, retryable: 4 },
    });
    assert.equal(calls.length, 2);
    for (const call of calls) {
      assert.deepEqual(
        call.params,
        call.text.includes('social_inbound_events')
          ? [TENANT_ID, null]
          : [TENANT_ID],
      );
      assert.match(call.text, /JOIN anvatrix\.channel_connections c ON c\.id=[je]\.connection_id/);
      assert.match(call.text, /c\.status IN \('active','token_expired'\)/);
      assert.doesNotMatch(call.text, /SELECT[^]*last_error AS|page_id|fb_page_id/i);
    }
    assert.equal(JSON.stringify(out).includes('last_error'), false);
  });

  it('isolates Instagram health and never queries the Facebook lead queue', async () => {
    const calls = [];
    const queryable = {
      async query(sql, params) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        calls.push({ text, params });
        assert.match(text, /social_inbound_events/);
        return { rows: [{ pending: 1, failed: 2, retryable: 2 }] };
      },
    };

    const out = await metaIngestHealth.getHealth(
      TENANT_ID, queryable, { platform: 'instagram' },
    );

    assert.deepEqual(out.lead, {
      pending: 0, retrying: 0, blocked: 0, failed: 0, retryable: 0,
    });
    assert.equal(out.social.failed, 2);
    assert.equal(out.needs_action, true);
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0].params, [TENANT_ID, 'instagram']);
  });

  it('uses a stable zero contract when queue health is unavailable', () => {
    assert.deepEqual(metaIngestHealth.emptyHealth(), {
      available: false,
      needs_action: false,
      lead: { pending: 0, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
      social: { pending: 0, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
      total: { pending: 0, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
    });
  });
});

describe('Meta failed-ingest retry', () => {
  it('requeues only safe rows bound to current connection generation ids', async () => {
    const calls = [];
    const client = {
      async query(sql, params = []) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        calls.push({ text, params });
        if (text === 'BEGIN' || text === 'COMMIT') return { rows: [], rowCount: 0 };
        if (text.startsWith('SELECT id FROM anvatrix.channel_connections')) {
          assert.deepEqual(params, [TENANT_ID, 'facebook']);
          assert.match(text, /status IN \('active','token_expired'\)/);
          assert.match(text, /FOR SHARE$/);
          return {
            rows: [{ id: FB_CONNECTION_ID }],
            rowCount: 1,
          };
        }
        if (text.startsWith('UPDATE anvatrix.ai_inbound_jobs')) {
          assert.deepEqual(params, [TENANT_ID, [FB_CONNECTION_ID]]);
          assert.match(text, /connection_id=ANY\(\$2::uuid\[\]\)/);
          assert.match(text, /status='dead'/);
          assert.match(text, /NOT LIKE 'ownership_changed%'/);
          assert.doesNotMatch(text, /page_id|fb_page_id/i);
          assert.equal(params[1].includes(OLD_CONNECTION_ID), false);
          return { rows: [], rowCount: 2 };
        }
        if (text.startsWith('UPDATE anvatrix.social_inbound_events')) {
          assert.deepEqual(params, [TENANT_ID, [FB_CONNECTION_ID], 'facebook']);
          assert.match(text, /status IN \('failed','dead'\)/);
          assert.match(text, /NOT LIKE 'ownership_changed%'/);
          assert.equal(params[1].includes(OLD_CONNECTION_ID), false);
          return { rows: [], rowCount: 1 };
        }
        if (text.includes('FROM anvatrix.ai_inbound_jobs j')) {
          return { rows: [{ pending: 2, retrying: 0, blocked: 0, failed: 0, retryable: 0 }] };
        }
        if (text.includes('FROM anvatrix.social_inbound_events e')) {
          assert.deepEqual(params, [TENANT_ID, 'facebook']);
          return { rows: [{ pending: 1, retrying: 0, blocked: 0, failed: 0, retryable: 0 }] };
        }
        throw new Error(`unexpected query: ${text}`);
      },
      release() {},
    };
    const pool = { connect: async () => client };

    const out = await metaIngestHealth.retryFailed(TENANT_ID, pool);
    assert.deepEqual(out, {
      requeued: { lead: 2, social: 1, total: 3 },
      ingest_health: {
        available: true,
        needs_action: false,
        lead: { pending: 2, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
        social: { pending: 1, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
        total: { pending: 3, retrying: 0, blocked: 0, failed: 0, retryable: 0 },
      },
    });
    assert.equal(calls[0].text, 'BEGIN');
    assert.equal(calls.at(-1).text, 'COMMIT');
  });

  it('retries Instagram without touching Facebook lead jobs', async () => {
    let leadUpdates = 0;
    const client = {
      async query(sql, params = []) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        if (text === 'BEGIN' || text === 'COMMIT') return { rows: [], rowCount: 0 };
        if (text.startsWith('SELECT id FROM anvatrix.channel_connections')) {
          assert.deepEqual(params, [TENANT_ID, 'instagram']);
          return { rows: [{ id: IG_CONNECTION_ID }], rowCount: 1 };
        }
        if (text.startsWith('UPDATE anvatrix.ai_inbound_jobs')) {
          leadUpdates += 1;
          return { rows: [], rowCount: 99 };
        }
        if (text.startsWith('UPDATE anvatrix.social_inbound_events')) {
          assert.deepEqual(params, [TENANT_ID, [IG_CONNECTION_ID], 'instagram']);
          return { rows: [], rowCount: 2 };
        }
        if (text.includes('FROM anvatrix.social_inbound_events e')) {
          assert.deepEqual(params, [TENANT_ID, 'instagram']);
          return { rows: [{ pending: 2 }] };
        }
        throw new Error(`unexpected query: ${text}`);
      },
      release() {},
    };

    const out = await metaIngestHealth.retryFailed(
      TENANT_ID, { connect: async () => client }, { platform: 'instagram' },
    );
    assert.equal(leadUpdates, 0);
    assert.deepEqual(out.requeued, { lead: 0, social: 2, total: 2 });
    assert.equal(out.ingest_health.lead.pending, 0);
    assert.equal(out.ingest_health.social.pending, 2);
  });

  it('rolls back atomically when either queue retry fails', async () => {
    let released = false;
    const calls = [];
    const client = {
      async query(sql) {
        const text = String(sql).replace(/\s+/g, ' ').trim();
        calls.push(text);
        if (text === 'BEGIN' || text === 'ROLLBACK') return { rows: [], rowCount: 0 };
        if (text.startsWith('SELECT id FROM anvatrix.channel_connections')) {
          return { rows: [{ id: FB_CONNECTION_ID }], rowCount: 1 };
        }
        if (text.startsWith('UPDATE anvatrix.ai_inbound_jobs')) {
          return { rows: [], rowCount: 1 };
        }
        if (text.startsWith('UPDATE anvatrix.social_inbound_events')) {
          throw new Error('temporary database failure');
        }
        throw new Error(`unexpected query: ${text}`);
      },
      release() { released = true; },
    };

    await assert.rejects(
      () => metaIngestHealth.retryFailed(TENANT_ID, { connect: async () => client }),
      /temporary database failure/,
    );
    assert.equal(calls.at(-1), 'ROLLBACK');
    assert.equal(calls.includes('COMMIT'), false);
    assert.equal(released, true);
  });
});
