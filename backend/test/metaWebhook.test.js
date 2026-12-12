'use strict';
// ============================================================================
// Shared Meta App webhook + social connect — PURE unit tests (NO DB). Covers the leadgen parser,
// the GET subscription challenge, the POST HMAC gate, and the masked Facebook connection shape.
// The DB-backed paths (resolveByAccount / upsertFacebook → channel_connections) are exercised only
// via payloads that DON'T reach them (empty entry → no resolve), so this runs without a migrated DB.
// ============================================================================

// config reads env at module load; set the shared-app secrets BEFORE requiring the route. dotenv
// does not override already-set process.env, so these win even if backend/.env lacks them.
process.env.META_APP_SECRET = process.env.META_APP_SECRET || 'zz111-meta-app-secret-abcdef123456';
process.env.META_INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET
  || 'zz111-instagram-app-secret-abcdef123456';
process.env.META_VERIFY_TOKEN = process.env.META_VERIFY_TOKEN || 'zz111-meta-verify-token';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const express = require('express');

const channelConnections = require('../src/services/channelConnections');
const metaAdvisoryLocks = require('../src/services/metaAdvisoryLocks');
const metaWebhookIngest = require('../src/services/metaWebhookIngest');
const metaWebhooks = require('../src/routes/metaWebhooks');
const social = require('../src/routes/social');
const { config } = require('../src/config');
const { adminPool } = require('../src/db');
const aiAgents = require('../src/services/aiAgents');

const APP_SECRET = process.env.META_APP_SECRET;
const INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET;
const VERIFY_TOKEN = process.env.META_VERIFY_TOKEN;
const sign = (bodyStr, secret) => crypto.createHmac('sha256', secret).update(bodyStr).digest('hex');

let server;
let BASE;

before(async () => {
  const app = express();
  app.use(express.json({ verify: (req, _res, buf) => { req.rawBody = buf; } }));
  app.use('/v1/webhooks/meta', metaWebhooks);
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(() => { if (server) server.close(); });

describe('parseLeadgen', () => {
  it('freezes the resolved tenant and connection generation in the durable job', async (t) => {
    let captured;
    t.mock.method(adminPool, 'query', async (sql, params) => {
      captured = { sql: String(sql), params };
      return { rows: [], rowCount: 1 };
    });
    await metaWebhooks.enqueueLeadgen({
      tenantId: '00000000-0000-4000-8000-000000000001',
      connectionId: '00000000-0000-4000-8000-000000000002',
    }, {
      leadgenId: 'leadgen-frozen-1', pageId: 'page-frozen-1', formId: 'form-1', adId: 'ad-1',
    });
    assert.match(captured.sql, /tenant_id, connection_id, platform/);
    assert.deepEqual(captured.params, [
      '00000000-0000-4000-8000-000000000001',
      '00000000-0000-4000-8000-000000000002',
      'leadgen-frozen-1', 'page-frozen-1', 'form-1', 'ad-1',
    ]);
  });

  it('extracts leadgen fields from a page payload', () => {
    const payload = {
      object: 'page',
      entry: [
        {
          id: '123456',
          changes: [
            {
              field: 'leadgen',
              value: { leadgen_id: 'L1', form_id: 'F1', ad_id: 'A1', page_id: '123456', created_time: 1700000000 },
            },
          ],
        },
      ],
    };
    const out = metaWebhooks.parseLeadgen(payload);
    assert.equal(out.length, 1);
    assert.equal(out[0].leadgenId, 'L1');
    assert.equal(out[0].pageId, '123456');
    assert.equal(out[0].formId, 'F1');
    assert.equal(out[0].adId, 'A1');
  });

  it('falls back to entry.id for pageId + ignores non-leadgen changes', () => {
    const payload = {
      entry: [
        { id: '999', changes: [
          { field: 'feed', value: {} },
          { field: 'leadgen', value: { leadgen_id: 'L2' } },
        ] },
      ],
    };
    const out = metaWebhooks.parseLeadgen(payload);
    assert.equal(out.length, 1);
    assert.equal(out[0].pageId, '999'); // from entry.id when value.page_id absent
    assert.equal(out[0].leadgenId, 'L2');
  });

  it('never throws on garbage', () => {
    assert.deepEqual(metaWebhooks.parseLeadgen(null), []);
    assert.deepEqual(metaWebhooks.parseLeadgen({}), []);
    assert.deepEqual(metaWebhooks.parseLeadgen({ entry: 'nope' }), []);
  });

  it('never treats an Instagram-object delivery as Facebook leadgen', () => {
    assert.deepEqual(metaWebhooks.parseLeadgen({
      object: 'instagram',
      entry: [{ id: 'IG1', changes: [{
        field: 'leadgen', value: { leadgen_id: 'forged-cross-app-lead' },
      }] }],
    }), []);
  });
});

describe('parseSocialEvents', () => {
  it('normalizes Facebook messages, comments, and reactions', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'page',
      entry: [{
        id: 'PAGE1',
        messaging: [{
          sender: { id: 'PSID1' }, recipient: { id: 'PAGE1' }, timestamp: 1700000000000,
          message: { mid: 'm_1', text: 'Hello' },
        }],
        changes: [
          { field: 'feed', value: {
            item: 'comment', comment_id: 'c_1', post_id: 'p_1', message: 'Price?',
            from: { id: 'USER1', name: 'Asha' }, created_time: 1700000000,
          } },
          { field: 'feed', value: {
            item: 'reaction', post_id: 'p_1', reaction_type: 'like', verb: 'add',
            from: { id: 'USER2', name: 'Ravi' }, created_time: 1700000001,
          } },
        ],
      }],
    });
    assert.equal(events.length, 3);
    assert.deepEqual(events.map((event) => event.kind), ['message', 'comment', 'reaction']);
    assert.equal(events[0].threadKey, 'dm:PSID1');
    assert.equal(events[1].threadKey, 'comment:p_1:USER1');
    assert.equal(events[1].actorName, 'Asha');
  });

  it('keeps a Facebook reaction carrying comment_id classified as a reaction', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'page',
      entry: [{
        id: 'PAGE1',
        changes: [{
          field: 'feed',
          value: {
            item: 'reaction',
            post_id: 'POST1',
            comment_id: 'COMMENT1',
            reaction_type: 'like',
            verb: 'add',
            from: { id: 'PAGE1', name: 'The Page' },
            created_time: 1700000001,
          },
        }],
      }],
    });

    assert.equal(events.length, 1);
    assert.equal(events[0].kind, 'reaction');
    assert.equal(events[0].messageType, 'reaction');
    assert.equal(events[0].direction, 'outbound');
    assert.equal(events[0].parentExternalId, 'COMMENT1');
    assert.equal(events[0].context.comment_id, 'COMMENT1');
  });

  it('normalizes Facebook Page mentions and only marks comment mentions replyable', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'page',
      entry: [{
        id: 'PAGE1',
        changes: [
          { field: 'mention', value: {
            post_id: 'POST1', message: '@brand in a post',
            from: { id: 'USER1', name: 'Asha' }, created_time: 1700000000,
          } },
          { field: 'mention', value: {
            post_id: 'POST2', comment_id: 'COMMENT2', message: '@brand in a comment',
            from: { id: 'USER2', name: 'Ravi' }, created_time: 1700000001,
          } },
        ],
      }],
    });
    assert.equal(events.length, 2);
    assert.ok(events.every((event) => event.kind === 'mention'));
    assert.equal(events[0].threadKey, 'mention:POST1:USER1');
    assert.equal(events[0].context.reply_supported, false);
    assert.equal(events[1].externalEventId, 'COMMENT2');
    assert.equal(events[1].context.reply_supported, true);
  });

  it('normalizes Facebook Messenger reaction and unreact deliveries', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'page',
      entry: [{
        id: 'PAGE1',
        messaging: [
          { sender: { id: 'PSID1' }, recipient: { id: 'PAGE1' }, timestamp: 1700000000001,
            reaction: { mid: 'MESSAGE1', action: 'react', reaction: 'love' } },
          { sender: { id: 'PSID1' }, recipient: { id: 'PAGE1' }, timestamp: 1700000000002,
            reaction: { mid: 'MESSAGE1', action: 'unreact', reaction: 'love' } },
        ],
      }],
    });
    assert.equal(events.length, 2);
    assert.ok(events.every((event) => event.kind === 'reaction'));
    assert.deepEqual(events.map((event) => event.body), ['love', 'love']);
    assert.notEqual(events[0].externalEventId, events[1].externalEventId);
  });

  it('keeps Instagram story replies in the sender DM thread while public mentions stay separate', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        messaging: [{
          sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000000,
          message: { mid: 'ig_m1', text: 'Story reply', reply_to: { story: { id: 'story1' } } },
        }],
        changes: [{
          field: 'mentions',
          value: { id: 'mention1', text: '@brand', from: { id: 'IGSID2', username: 'riya' }, media_id: 'media1' },
        }],
      }],
    });
    assert.equal(events.length, 2);
    assert.equal(events[0].channelKind, 'dm');
    assert.equal(events[0].messageType, 'story_reply');
    assert.equal(events[0].threadKey, 'dm:IGSID1');
    assert.equal(events[1].kind, 'mention');
    assert.equal(events[1].actorName, 'riya');
    assert.equal(events[1].threadKey, 'mention:media1:IGSID2');
  });

  it('accepts the current top-level Instagram comment webhook shape', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        field: 'comments',
        value: {
          id: 'COMMENT1',
          text: 'Can you share the price?',
          from: { id: 'IGSID1', username: 'asha' },
          media: { id: 'MEDIA1', media_product_type: 'REELS' },
          timestamp: 1700000000,
        },
      }],
    });
    assert.equal(events.length, 1);
    assert.equal(events[0].kind, 'comment');
    assert.equal(events[0].actorUsername, 'asha');
    assert.equal(events[0].threadKey, 'comment:MEDIA1:IGSID1');
    assert.equal(events[0].context.media_product_type, 'REELS');
  });

  it('retains Meta\'s username-only Instagram comment shape for actor hydration', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        field: 'comments',
        value: {
          id: 'COMMENT-NO-ACTOR-ID',
          text: 'Can you share the price?',
          from: { username: 'asha' },
          media: { id: 'MEDIA1', media_product_type: 'REELS' },
          timestamp: 1700000000,
        },
      }],
    });

    assert.equal(events.length, 1);
    assert.equal(events[0].actorId, null);
    assert.equal(events[0].identityId, 'provisional:comment:COMMENT-NO-ACTOR-ID');
    assert.equal(events[0].actorUsername, 'asha');
    assert.equal(
      events[0].threadKey,
      'comment:MEDIA1:provisional:comment:COMMENT-NO-ACTOR-ID',
    );
    assert.equal(events[0].context.actor_identity_provisional, true);
    assert.equal(events[0].context.actor_hydration_id, 'COMMENT-NO-ACTOR-ID');
    assert.equal(events[0].context.reply_supported, true);
  });

  it('retains actorless Instagram mentions but does not advertise ordinary comment reply', () => {
    const [event] = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        changes: [{
          field: 'mentions',
          value: { comment_id: 'MENTION1', text: '@brand', media_id: 'MEDIA1' },
        }],
      }],
    });

    assert.equal(event.identityId, 'provisional:mention:MENTION1');
    assert.equal(event.context.actor_identity_provisional, true);
    assert.equal(event.context.reply_supported, false);
  });

  it('classifies Instagram story mentions and message reactions', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        messaging: [
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000000,
            message: {
              mid: 'STORY_MENTION1',
              attachments: [{ type: 'story_mention', payload: { url: 'https://example.invalid/story' } }],
            },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000001,
            reaction: { mid: 'MESSAGE1', action: 'react', reaction: 'love' },
          },
        ],
      }],
    });
    assert.equal(events.length, 2);
    assert.equal(events[0].kind, 'mention');
    assert.equal(events[0].channelKind, 'dm');
    assert.equal(events[0].threadKey, 'dm:IGSID1');
    assert.equal(events[0].messageType, 'mention');
    assert.equal(events[1].kind, 'reaction');
    assert.equal(events[1].channelKind, 'dm');
    assert.equal(events[1].threadKey, 'dm:IGSID1');
    assert.equal(events[1].parentExternalId, 'MESSAGE1');
  });

  it('normalizes Instagram message edits and deletions as durable mutations', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        messaging: [
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000001,
            message_edit: { mid: 'MESSAGE1', text: 'Edited text', num_edit: 2 },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000002,
            message: { mid: 'MESSAGE1', is_deleted: true },
          },
        ],
      }],
    });
    assert.equal(events.length, 2);
    assert.equal(events[0].messageMutation, 'edit');
    assert.equal(events[0].mutationTargetId, 'MESSAGE1');
    assert.equal(events[0].mutationVersion, 2);
    assert.equal(events[0].body, 'Edited text');
    assert.equal(events[1].messageMutation, 'delete');
    assert.equal(events[1].mutationTargetId, 'MESSAGE1');
    assert.equal(events[1].body, null);
    assert.notEqual(events[0].externalEventId, events[1].externalEventId);
  });

  it('keeps DM, story reply, story mention, reaction, and read receipt in one Instagram thread', () => {
    const events = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        messaging: [
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000000,
            message: { mid: 'DM1', text: 'Hello' },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000001,
            message: { mid: 'STORY1', text: 'Nice!', reply_to: { story: { id: 'S1' } } },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000002,
            message: {
              mid: 'MENTION1',
              attachments: [{ type: 'story_mention', payload: { url: 'https://example.invalid/s1' } }],
            },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000003,
            reaction: { mid: 'DM1', action: 'react', reaction: 'love' },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000004,
            read: { mid: 'DM1', watermark: 1700000000004 },
          },
        ],
      }],
    });

    assert.equal(events.length, 5);
    assert.deepEqual(new Set(events.map((event) => event.threadKey)), new Set(['dm:IGSID1']));
    assert.ok(events.every((event) => event.channelKind === 'dm'));
    assert.deepEqual(events.map((event) => event.messageType), [
      'text', 'story_reply', 'mention', 'reaction', 'read',
    ]);
    assert.ok(events.every((event) => event.messagingSurface === true));
  });

  it('uses delivery timestamps in Instagram and Facebook reaction event IDs', () => {
    const instagram = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: 'IG1',
        messaging: [
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000001,
            reaction: { mid: 'MESSAGE1', action: 'react', reaction: 'love' },
          },
          {
            sender: { id: 'IGSID1' }, recipient: { id: 'IG1' }, timestamp: 1700000000002,
            reaction: { mid: 'MESSAGE1', action: 'react', reaction: 'love' },
          },
        ],
      }],
    });
    assert.equal(instagram.length, 2);
    assert.notEqual(instagram[0].externalEventId, instagram[1].externalEventId);
    assert.match(instagram[0].externalEventId, /1700000000001$/);
    assert.match(instagram[1].externalEventId, /1700000000002$/);

    const facebook = metaWebhooks.parseSocialEvents({
      object: 'page',
      entry: [{
        id: 'PAGE1',
        changes: [
          { field: 'feed', value: {
            item: 'reaction', post_id: 'POST1', reaction_type: 'like', verb: 'add',
            from: { id: 'USER1' }, created_time: 1700000001,
          } },
          { field: 'feed', value: {
            item: 'reaction', post_id: 'POST1', reaction_type: 'like', verb: 'add',
            from: { id: 'USER1' }, created_time: 1700000002,
          } },
        ],
      }],
    });
    assert.equal(facebook.length, 2);
    assert.notEqual(facebook[0].externalEventId, facebook[1].externalEventId);
    assert.match(facebook[0].externalEventId, /1700000001$/);
    assert.match(facebook[1].externalEventId, /1700000002$/);
  });

  it('keeps different commenters on the same post in separate lead threads', () => {
    const events = metaWebhooks.parseSocialEvents({ object: 'instagram', entry: [{ id: 'IG1', changes: [
      { field: 'comments', value: { id: 'c1', media_id: 'media1', text: 'First', from: { id: 'U1' } } },
      { field: 'comments', value: { id: 'c2', media_id: 'media1', text: 'Second', from: { id: 'U2' } } },
    ] }] });
    assert.equal(events.length, 2);
    assert.notEqual(events[0].threadKey, events[1].threadKey);
  });

  it('never throws on malformed social payloads', () => {
    assert.deepEqual(metaWebhooks.parseSocialEvents(null), []);
    assert.deepEqual(metaWebhooks.parseSocialEvents({ entry: 'bad' }), []);
    assert.deepEqual(metaWebhooks.parseSocialEvents({ entry: [{ id: null }] }), []);
  });
});

describe('parseInstagramEvents', () => {
  it('extracts Instagram DMs and comments', () => {
    const out = metaWebhooks.parseInstagramEvents({ object: 'instagram', entry: [{ id: '1789',
      messaging: [{ sender: { id: 'u1' }, recipient: { id: '1789' }, message: { mid: 'm1', text: 'Hi' } }],
      changes: [{ field: 'comments', value: { id: 'c1', text: 'Interested', from: { id: 'u2' }, media_id: 'media1' } }],
    }] });
    assert.equal(out.length, 2);
    assert.equal(out[0].type, 'message');
    assert.equal(out[1].externalId, 'c1');
  });

  it('accepts top-level Instagram field/value deliveries', () => {
    const out = metaWebhooks.parseInstagramEvents({
      object: 'instagram',
      entry: [{
        id: '1789',
        field: 'comments',
        value: { id: 'c2', text: 'Interested', from: { id: 'u2' }, media_id: 'media2' },
      }],
    });
    assert.equal(out.length, 1);
    assert.equal(out[0].externalId, 'c2');
  });

  it('never serializes a missing Instagram comment actor as the string undefined', () => {
    const [event] = metaWebhooks.parseInstagramEvents({
      object: 'instagram',
      entry: [{
        id: '1789', field: 'comments',
        value: { id: 'c-no-actor', text: 'Interested', from: { username: 'asha' } },
      }],
    });
    assert.equal(event.senderId, null);
  });

  it('uses a valid entry-level provider time when a change omits its own timestamp', () => {
    const entryTime = 1700000123;
    const [event] = metaWebhooks.parseSocialEvents({
      object: 'instagram',
      entry: [{
        id: '1789', time: entryTime, field: 'comments',
        value: { id: 'c-entry-time', text: 'Interested', from: { id: 'u2' }, media_id: 'media2' },
      }],
    });

    assert.equal(event.providerTimestampPresent, true);
    assert.equal(event.occurredAt, new Date(entryTime * 1000).toISOString());
  });
});

describe('GET /v1/webhooks/meta (subscription verify)', () => {

  it('echoes hub.challenge when the verify token matches', async () => {
    const qs = new URLSearchParams({
      'hub.mode': 'subscribe',
      'hub.verify_token': VERIFY_TOKEN,
      'hub.challenge': 'ping-42',
    });
    const res = await fetch(`${BASE}/v1/webhooks/meta?${qs.toString()}`);
    assert.equal(res.status, 200);
    assert.equal(await res.text(), 'ping-42');
  });

  it('rejects a wrong verify token with 403', async () => {
    const qs = new URLSearchParams({
      'hub.mode': 'subscribe',
      'hub.verify_token': 'wrong-token',
      'hub.challenge': 'x',
    });
    const res = await fetch(`${BASE}/v1/webhooks/meta?${qs.toString()}`);
    assert.equal(res.status, 403);
  });
});

describe('POST /v1/webhooks/meta (HMAC)', () => {
  it('verifies raw bytes before JSON parsing on the production gate', async () => {
    const gatedApp = express();
    let globalParserCalls = 0;
    let handlerCalls = 0;
    gatedApp.post('/v1/webhooks/meta', metaWebhooks.hmacJsonGate);
    gatedApp.use(express.json({
      verify() { globalParserCalls += 1; },
    }));
    gatedApp.post('/v1/webhooks/meta', (req, res) => {
      handlerCalls += 1;
      res.json({
        verified: req.metaSignatureVerified,
        credential: req.metaSignatureCredential,
        object: req.body.object,
      });
    });
    gatedApp.use((error, _req, res, _next) => {
      res.status(error.status || 500).json({ error: error.status === 413 ? 'body_too_large' : 'bad_body' });
    });
    const gatedServer = gatedApp.listen(0);
    await new Promise((resolve) => gatedServer.once('listening', resolve));
    const url = `http://127.0.0.1:${gatedServer.address().port}/v1/webhooks/meta`;
    try {
      const malformed = '{"object":';
      const invalid = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': 'sha256=deadbeefdeadbeef',
        },
        body: malformed,
      });
      assert.equal(invalid.status, 401, 'bad HMAC wins before malformed JSON parsing');

      const signedMalformed = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(malformed, APP_SECRET)}`,
        },
        body: malformed,
      });
      assert.equal(signedMalformed.status, 400);

      const body = JSON.stringify({ object: 'page', entry: [] });
      const valid = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(body, APP_SECRET)}`,
        },
        body,
      });
      assert.equal(valid.status, 200);
      assert.deepEqual(await valid.json(), {
        verified: true,
        credential: 'shared_meta',
        object: 'page',
      });

      const instagramBody = JSON.stringify({ object: 'instagram', entry: [] });
      const directInstagram = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(instagramBody, INSTAGRAM_APP_SECRET)}`,
        },
        body: instagramBody,
      });
      assert.equal(directInstagram.status, 200);
      assert.deepEqual(await directInstagram.json(), {
        verified: true,
        credential: 'instagram_business',
        object: 'instagram',
      });

      const sharedInstagram = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(instagramBody, APP_SECRET)}`,
        },
        body: instagramBody,
      });
      assert.equal(sharedInstagram.status, 200);
      assert.equal((await sharedInstagram.json()).credential, 'shared_meta');

      const directFacebook = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(body, INSTAGRAM_APP_SECRET)}`,
        },
        body,
      });
      assert.equal(directFacebook.status, 401,
        'the Instagram app secret must not authorize Facebook Page deliveries');
      assert.equal(globalParserCalls, 0, 'the global JSON parser sees an already-consumed request');
      assert.equal(handlerCalls, 3);

      const oversized = await fetch(url, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': 'sha256=invalid-oversized-body',
        },
        body: `{"padding":"${'x'.repeat(1024 * 1024)}"}`,
      });
      assert.equal(oversized.status, 413);
      assert.equal(oversized.headers.get('ratelimit-limit'), '30',
        'raw parser failures pass through the invalid-attempt limiter');
      assert.equal(handlerCalls, 3);
    } finally {
      await new Promise((resolve) => gatedServer.close(resolve));
    }
  });

  it('rejects a bad signature with 401', async () => {
    const body = JSON.stringify({ object: 'page', entry: [] });
    const res = await fetch(`${BASE}/v1/webhooks/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': 'sha256=deadbeefdeadbeef' },
      body,
    });
    assert.equal(res.status, 401);
  });

  it('acks a valid signature with no leadgen events when routing storage is ready', async () => {
    const body = JSON.stringify({ object: 'page', entry: [] });
    const originalRoutingTableReady = channelConnections.routingTableReady;
    channelConnections.routingTableReady = async () => true;
    try {
      const res = await fetch(`${BASE}/v1/webhooks/meta`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': `sha256=${sign(body, APP_SECRET)}` },
        body,
      });
      assert.equal(res.status, 200);
      const json = await res.json();
      assert.equal(json.ok, true);
      assert.equal(json.leads, 0);
    } finally {
      channelConnections.routingTableReady = originalRoutingTableReady;
    }
  });

  // 26-Sep-2026: Meta sends account_update (its spam warnings and restrictions) only to the app's
  // default callback, so an Embedded Signup tenant's bot is paused from here.
  describe('WhatsApp account signals on the app-level callback', () => {
    const TENANT = '00000000-0000-4000-8000-0000000000aa';
    const violation = (wabaId) => JSON.stringify({
      object: 'whatsapp_business_account',
      entry: [{ id: wabaId, time: 1758850000, changes: [{ field: 'account_update', value: { event: 'ACCOUNT_VIOLATION', violation_info: { violation_type: 'SPAM' } } }] }],
    });
    const post = (body) => fetch(`${BASE}/v1/webhooks/meta`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': `sha256=${sign(body, APP_SECRET)}` },
      body,
    });
    // tenant_comms_config: WABA 'WABA-OWNED' belongs to TENANT; nothing else is linked.
    const fakeConfig = (t) => t.mock.method(adminPool, 'query', async (sql, params) => {
      const s = String(sql);
      if (/wa_cloud_waba_id = ANY/.test(s)) {
        return { rows: (params[0] || []).includes('WABA-OWNED') ? [{ tenant_id: TENANT, wa_cloud_waba_id: 'WABA-OWNED' }] : [] };
      }
      if (/FROM anvatrix\.tenant_comms_config WHERE tenant_id/.test(s)) return { rows: [{ tenant_id: TENANT, wa_cloud_waba_id: 'WABA-OWNED' }] };
      return { rows: [{ t: 'anvatrix.tenant_comms_config', exists: true, to_regclass: 'anvatrix.tenant_comms_config' }] };
    });

    it('pauses the tenant that owns the WhatsApp account', async (t) => {
      fakeConfig(t);
      const calls = [];
      t.mock.method(aiAgents, 'pauseWhatsAppReplies', async (tenantId, opts) => { calls.push({ tenantId, ...opts }); return { paused: true, failed: false }; });
      const res = await post(violation('WABA-OWNED'));
      assert.equal(res.status, 200);
      assert.equal((await res.json()).whatsapp_account_tenants, 1);
      assert.equal(calls.length, 1);
      assert.equal(calls[0].tenantId, TENANT);
      assert.match(calls[0].reason, /account_update ACCOUNT_VIOLATION/);
      assert.match(calls[0].detail, /violation: SPAM/);
    });

    it('asks Meta to redeliver when the pause could not be written', async (t) => {
      fakeConfig(t);
      t.mock.method(aiAgents, 'pauseWhatsAppReplies', async () => ({ paused: false, failed: true }));
      const res = await post(violation('WABA-OWNED'));
      assert.equal(res.status, 500);
    });

    it('drops a signal for a WhatsApp account no tenant has linked', async (t) => {
      fakeConfig(t);
      const calls = [];
      t.mock.method(aiAgents, 'pauseWhatsAppReplies', async (...a) => { calls.push(a); return { paused: true, failed: false }; });
      const res = await post(violation('WABA-SOMEONE-ELSE'));
      assert.equal(res.status, 200);
      assert.equal((await res.json()).whatsapp_account_tenants, 0);
      assert.equal(calls.length, 0);
    });
  });

  it('binds the direct Instagram secret to Instagram payloads in the defensive handler', async () => {
    const instagramBody = JSON.stringify({ object: 'instagram', entry: [] });
    const originalRoutingTableReady = channelConnections.routingTableReady;
    channelConnections.routingTableReady = async () => true;
    try {
      const instagram = await fetch(`${BASE}/v1/webhooks/meta`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(instagramBody, INSTAGRAM_APP_SECRET)}`,
        },
        body: instagramBody,
      });
      assert.equal(instagram.status, 200);

      const pageBody = JSON.stringify({ object: 'page', entry: [] });
      const page = await fetch(`${BASE}/v1/webhooks/meta`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(pageBody, INSTAGRAM_APP_SECRET)}`,
        },
        body: pageBody,
      });
      assert.equal(page.status, 401);
    } finally {
      channelConnections.routingTableReady = originalRoutingTableReady;
    }
  });

  it('carries the defensive handler signing credential into inline Instagram ingest', async (t) => {
    t.mock.method(channelConnections, 'routingTableReady', async () => true);
    const seen = [];
    t.mock.method(metaWebhookIngest, 'processSocialEvent', async (event, opts) => {
      seen.push({ event, signatureCredential: opts.signatureCredential });
      return {
        status: 'handled', enqueued: true,
        conn: { tenantId: '00000000-0000-4000-8000-000000000001' },
      };
    });
    const payload = {
      object: 'instagram',
      entry: [{
        id: 'IG-DOMAIN-1',
        messaging: [{
          sender: { id: 'IG-USER-1' }, recipient: { id: 'IG-DOMAIN-1' },
          timestamp: 1700000000000,
          message: { mid: 'ig-domain-message-1', text: 'Hello' },
        }],
      }],
    };
    const body = JSON.stringify(payload);
    for (const secret of [INSTAGRAM_APP_SECRET, APP_SECRET]) {
      // eslint-disable-next-line no-await-in-loop
      const response = await fetch(`${BASE}/v1/webhooks/meta`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'X-Hub-Signature-256': `sha256=${sign(body, secret)}`,
        },
        body,
      });
      // eslint-disable-next-line no-await-in-loop
      assert.equal(response.status, 200, JSON.stringify(await response.json()));
    }
    assert.deepEqual(seen.map((item) => item.signatureCredential), [
      'instagram_business',
      'shared_meta',
    ]);
    assert.ok(seen.every((item) => item.event.platform === 'instagram'));
  });
});

describe('social.shapeFacebook (masking)', () => {
  it('reports not-connected for a null row + never leaks a token', () => {
    const s = social.shapeFacebook(null);
    assert.equal(s.connected, false);
    assert.equal(s.page_token_set, false);
    assert.equal(s.page_id, null);
    assert.ok(s.webhook_url.endsWith('/v1/webhooks/meta'));
    assert.ok(!('page_token' in s)); // the raw token is NEVER in the shape
  });

  it('reports connected when active + page + token are present', () => {
    const s = social.shapeFacebook({
      status: 'active', fb_page_id: '123456', page_token_enc: 'iv:tag:ct',
      capabilities: { meta_user_ref: 'internal-only', page_tasks: [] },
    });
    assert.equal(s.connected, true);
    assert.equal(s.page_token_set, true);
    assert.equal(s.page_id, '123456');
    assert.ok(!('page_token' in s));
    assert.ok(!('meta_user_ref' in s.capabilities));
  });

  it('keeps revoked tombstones completely private from fresh onboarding', () => {
    const facebook = social.shapeFacebook({
      status: 'revoked',
      external_account_id: 'revoked:connection-1',
      fb_page_id: '123456',
      fb_page_name: 'Retired Page',
      page_token_enc: null,
      scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MANAGE'], meta_user_ref: 'internal-only' },
      last_error: 'disconnected_by_admin',
    });
    const instagram = social.shapeInstagram({
      status: 'revoked',
      external_account_id: 'revoked:connection-2',
      ig_business_id: '654321',
      ig_username: 'retired_account',
      page_token_enc: null,
      scopes: [
        ...social.INSTAGRAM_REQUIRED_PERMISSIONS,
        ...social.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
      ],
      capabilities: { page_tasks: ['MANAGE'], meta_user_ref: 'internal-only' },
      last_error: 'disconnected_by_admin',
    });

    assert.equal(facebook.connected, false);
    assert.equal(facebook.status, null);
    assert.equal(facebook.page_id, null);
    assert.equal(facebook.page_name, null);
    assert.equal(facebook.last_error, null);
    assert.deepEqual(facebook.permissions, []);
    assert.deepEqual(facebook.subscribed_fields, []);
    assert.deepEqual(facebook.capabilities, {});
    assert.equal(instagram.connected, false);
    assert.equal(instagram.status, null);
    assert.equal(instagram.business_id, null);
    assert.equal(instagram.username, null);
    assert.equal(instagram.last_error, null);
    assert.deepEqual(instagram.permissions, []);
  });

  it('exposes only safe, independently shaped history summaries', () => {
    const internalHistory = {
      status: 'retry', messages_enqueued: 12, messages_skipped: 2,
      last_error_code: 'provider_transient', conversation_after: 'opaque-cursor',
      pending_messages: [{ id: 'MID-SECRET' }], lease_owner: 'worker-secret',
    };
    const facebook = social.shapeFacebook({
      status: 'active', fb_page_id: '123456', page_token_enc: 'iv:tag:ct',
      capabilities: {
        meta_user_ref: 'internal-only', page_tasks: [], history_backfill: internalHistory,
      },
    });
    const instagram = social.shapeInstagram({
      status: 'active', ig_business_id: '654321', page_token_enc: 'iv:tag:ct',
      capabilities: {
        meta_user_ref: 'internal-only', facebook_page_id: '123456',
        history_backfill: { ...internalHistory, status: 'complete', completed_at: '2026-07-11T12:00:00Z' },
      },
    });
    assert.deepEqual(facebook.history_backfill, {
      status: 'retry', messages_enqueued: 12, messages_skipped: 2,
      completed_at: null, blocker: 'provider_transient',
    });
    assert.deepEqual(instagram.history_backfill, {
      status: 'complete', messages_enqueued: 12, messages_skipped: 2,
      completed_at: '2026-07-11T12:00:00.000Z', blocker: null,
    });
    assert.equal(Object.hasOwn(facebook.capabilities, 'history_backfill'), false);
    const serialized = JSON.stringify({ facebook, instagram });
    assert.equal(serialized.includes('opaque-cursor'), false);
    assert.equal(serialized.includes('MID-SECRET'), false);
    assert.equal(serialized.includes('worker-secret'), false);
    assert.equal(serialized.includes('internal-only'), false);
  });

  it('does not infer App Review/Live readiness from scopes and subscriptions', () => {
    const savedPublicTrafficApproved = config.meta.publicTrafficApproved;
    config.meta.publicTrafficApproved = false;
    try {
      const s = social.shapeFacebook({
        status: 'active',
        fb_page_id: '123456',
        page_token_enc: 'iv:tag:ct',
        scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
        subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
        capabilities: {
          page_tasks: [
            'PROFILE_PLUS_MESSAGING', 'PROFILE_PLUS_MODERATE', 'PROFILE_PLUS_ADVERTISE',
          ],
        },
        last_error: null,
      });
      assert.equal(s.operations_ready, true);
      assert.equal(s.public_traffic_approved, false);
      assert.equal(s.production_ready, false);
    } finally {
      config.meta.publicTrafficApproved = savedPublicTrafficApproved;
    }
  });

  it('requires production Business Login configuration and enabled queue workers', () => {
    const savedPublic = config.meta.publicTrafficApproved;
    const savedConfigId = config.meta.loginConfigId;
    const savedFacebookConfigId = config.meta.facebookLoginConfigId;
    const savedSocialWorker = config.socialInbox.sweeperEnabled;
    const savedSubscriptionWorker = config.metaSubscriptionRepair.sweeperEnabled;
    config.meta.publicTrafficApproved = true;
    config.meta.loginConfigId = null;
    config.meta.facebookLoginConfigId = null;
    config.socialInbox.sweeperEnabled = true;
    config.metaSubscriptionRepair.sweeperEnabled = true;
    const row = {
      status: 'active', fb_page_id: '123456', page_token_enc: 'iv:tag:ct',
      scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
      last_error: null,
    };
    try {
      let shaped = social.shapeFacebook(row);
      assert.equal(shaped.operations_ready, true);
      assert.equal(shaped.business_login_configured, false);
      assert.equal(shaped.production_ready, false);

      config.meta.loginConfigId = 'flb-config-id';
      shaped = social.shapeFacebook(row);
      assert.equal(shaped.production_ready, true);

      config.metaSubscriptionRepair.sweeperEnabled = false;
      shaped = social.shapeFacebook(row);
      assert.equal(shaped.operations_ready, false);
      assert.equal(shaped.production_ready, false);
      assert.ok(shaped.missing_workers.includes('subscription_repair'));
      config.metaSubscriptionRepair.sweeperEnabled = true;

      config.socialInbox.sweeperEnabled = false;
      shaped = social.shapeFacebook(row);
      assert.equal(shaped.operations_ready, false);
      assert.equal(shaped.production_ready, false);
      assert.equal(shaped.workers_ready, false);
      assert.ok(shaped.missing_workers.includes('social_inbox'));
    } finally {
      config.meta.publicTrafficApproved = savedPublic;
      config.meta.loginConfigId = savedConfigId;
      config.meta.facebookLoginConfigId = savedFacebookConfigId;
      config.socialInbox.sweeperEnabled = savedSocialWorker;
      config.metaSubscriptionRepair.sweeperEnabled = savedSubscriptionWorker;
    }
  });

  it('requires Page messaging and advertise tasks for technical readiness', () => {
    const s = social.shapeFacebook({
      status: 'active',
      fb_page_id: '123456',
      page_token_enc: 'iv:tag:ct',
      scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING'] },
      last_error: null,
    });
    assert.deepEqual(s.missing_page_tasks, ['ADVERTISE']);
    assert.equal(s.operations_ready, false);
  });

  // MODERATE only ever gated comment moderation. While the comment scopes are
  // withheld it must not be demanded, or a Page role that can message and
  // advertise would be rejected for a capability this build does not ship.
  it('does not demand the MODERATE Page task while comment scopes are withheld', () => {
    const s = social.shapeFacebook({
      status: 'active',
      fb_page_id: '123456',
      page_token_enc: 'iv:tag:ct',
      scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING', 'ADVERTISE'] },
      last_error: null,
    });
    assert.deepEqual(s.missing_page_tasks, []);
    assert.deepEqual(s.missing_permissions, []);
  });

  it('keeps Meta readiness blocked when the durable inbox deployment is incomplete', () => {
    const s = social.shapeFacebook({
      status: 'active',
      fb_page_id: '123456',
      page_token_enc: 'iv:tag:ct',
      scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
      subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
      last_error: null,
    }, { deploymentReady: false });

    assert.equal(s.deployment_ready, false);
    assert.equal(s.operations_ready, false);
    assert.equal(s.production_ready, false);
  });

  it('exposes encryption readiness and blocks Facebook/Instagram operations without it', () => {
    const savedKey = config.dbEncryptionKey;
    const savedPublicTrafficApproved = config.meta.publicTrafficApproved;
    config.dbEncryptionKey = null;
    config.meta.publicTrafficApproved = true;
    try {
      const facebook = {
        status: 'active',
        fb_page_id: '123456',
        page_token_enc: 'iv:tag:ct',
        scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
        subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
        capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
        last_error: null,
      };
      const instagram = {
        status: 'active',
        ig_business_id: '654321',
        page_token_enc: 'iv:tag:ct',
        scopes: social.INSTAGRAM_REQUIRED_PERMISSIONS,
        subscribed_fields: social.INSTAGRAM_SUBSCRIBED_FIELDS,
        last_error: null,
      };

      const shaped = social.shapeFacebook(facebook);
      const shapedInstagram = social.shapeInstagram(instagram);

      assert.equal(shaped.encryption_ready, false);
      assert.equal(shaped.operations_ready, false);
      assert.equal(shaped.production_ready, false);
      assert.equal(shapedInstagram.operations_ready, false);
      assert.equal(shapedInstagram.production_ready, false);
      assert.equal(Object.hasOwn(shaped, 'db_encryption_key'), false);
    } finally {
      config.dbEncryptionKey = savedKey;
      config.meta.publicTrafficApproved = savedPublicTrafficApproved;
    }
  });

  it('requires Page metadata/engagement permissions and messaging task for Instagram readiness', () => {
    const instagram = {
      status: 'active',
      ig_business_id: '654321',
      page_token_enc: 'iv:tag:ct',
      scopes: [
        ...social.INSTAGRAM_REQUIRED_PERMISSIONS,
        ...social.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
      ],
      subscribed_fields: social.INSTAGRAM_SUBSCRIBED_FIELDS,
      capabilities: { page_tasks: ['MESSAGING'] },
      last_error: null,
    };

    const ready = social.shapeInstagram(instagram);
    assert.equal(ready.operations_ready, true);
    assert.deepEqual(ready.missing_page_permissions, []);
    assert.deepEqual(ready.missing_page_tasks, []);

    const missingPermission = social.shapeInstagram({
      ...instagram,
      scopes: instagram.scopes.filter((scope) => scope !== 'pages_manage_metadata'),
    });
    assert.equal(missingPermission.operations_ready, false);
    assert.deepEqual(missingPermission.missing_page_permissions, ['pages_manage_metadata']);

    const missingEngagement = social.shapeInstagram({
      ...instagram,
      scopes: instagram.scopes.filter((scope) => scope !== 'pages_read_engagement'),
    });
    assert.equal(missingEngagement.operations_ready, false);
    assert.deepEqual(
      missingEngagement.missing_page_permissions,
      ['pages_read_engagement'],
    );

    const missingTask = social.shapeInstagram({
      ...instagram,
      capabilities: { page_tasks: ['MODERATE'] },
    });
    assert.equal(missingTask.operations_ready, false);
    assert.deepEqual(missingTask.missing_page_tasks, ['MESSAGING']);
  });
});

describe('Facebook OAuth app return', () => {
  it('contains both native path and Flutter-web hash route', () => {
    const url = social.buildFacebookReturnUrl({ fb_oauth: 'state-123' });
    assert.match(url, /\/app\/social\/facebook-connect\?fb_oauth=state-123#/);
    assert.match(url, /#\/app\/social\/facebook-connect\?fb_oauth=state-123$/);
  });

  it('does not expose the legacy manual Page-token connect route', () => {
    const manualPut = social.stack.some((layer) => layer.route
      && layer.route.path === '/facebook'
      && layer.route.methods.put);
    assert.equal(manualPut, false);
  });

  it('holds a tenant advisory lock across the complete provider workflow', async () => {
    const events = [];
    let released = false;
    const client = {
      async query(sql, params) {
        events.push({ sql: String(sql), params });
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: true }] };
        }
        return { rows: [{ locked: true }] };
      },
      release() { released = true; },
    };
    const pool = { connect: async () => client };

    const result = await social.withMetaConnectionLock(
      '00000000-0000-4000-8000-000000000001',
      async () => {
        events.push({ sql: 'provider-work' });
        return 'done';
      },
      pool,
    );

    assert.equal(result, 'done');
    assert.match(events[0].sql, /pg_try_advisory_lock/);
    assert.equal(events[1].sql, 'provider-work');
    assert.match(events[2].sql, /pg_advisory_unlock/);
    assert.deepEqual(events[0].params, ['meta:tenant:00000000-0000-4000-8000-000000000001']);
    assert.equal(released, true);
  });

  it('destroys a direct client when unlock proves session ownership was lost', async () => {
    let releaseArg = null;
    const client = {
      async query(sql) {
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: false }] };
        }
        return { rows: [{ locked: true }] };
      },
      release(error) { releaseArg = error; },
    };

    let failure = null;
    await assert.rejects(
      social.withMetaConnectionLock(
        '00000000-0000-4000-8000-000000000001',
        async () => 'done',
        { connect: async () => client },
      ),
      (error) => {
        failure = error;
        return error && error.code === 'meta_advisory_unlock_not_owned';
      },
    );

    assert.equal(releaseArg, failure);
  });

  it('fully unwinds a lock-acquisition deadlock before one safe retry', async () => {
    const tenantId = '00000000-0000-4000-8000-000000000001';
    const userLock = metaAdvisoryLocks.userKey('meta-user-ref');
    const accountLock = metaAdvisoryLocks.accountKey('instagram', '99999');
    const events = [];
    let deadlocked = false;
    let providerWork = 0;
    let releases = 0;
    const client = {
      async query(sql, params = []) {
        const statement = String(sql);
        const key = params[0];
        if (statement.includes('pg_advisory_unlock')) {
          events.push(`unlock:${key}`);
          return { rows: [{ pg_advisory_unlock: true }] };
        }
        if (statement.includes('pg_try_advisory_lock')) {
          events.push(`lock:${key}`);
          if (key === accountLock && !deadlocked) {
            deadlocked = true;
            throw Object.assign(new Error('deadlock detected'), { code: '40P01' });
          }
          return { rows: [{ locked: true }] };
        }
        throw new Error(`unexpected query: ${statement}`);
      },
      release() {
        releases += 1;
        events.push('release');
      },
    };
    const pool = { connect: async () => client };

    const result = await social.withMetaConnectionLockRetry(
      tenantId,
      (connectionClient) => metaAdvisoryLocks.withSessionLocks(
        connectionClient,
        [userLock],
        () => metaAdvisoryLocks.withSessionLocks(
          connectionClient,
          [accountLock],
          async () => {
            providerWork += 1;
            events.push('provider-work');
            return 'done';
          },
        ),
      ),
      pool,
      { maxAttempts: 2, retryDelay: async () => events.push('retry-delay') },
    );

    const tenantLock = metaAdvisoryLocks.tenantKey(tenantId);
    assert.equal(result, 'done');
    assert.equal(providerWork, 1);
    assert.equal(releases, 2);
    assert.deepEqual(events, [
      `lock:${tenantLock}`,
      `lock:${userLock}`,
      `lock:${accountLock}`,
      `unlock:${userLock}`,
      `unlock:${tenantLock}`,
      'release',
      'retry-delay',
      `lock:${tenantLock}`,
      `lock:${userLock}`,
      `lock:${accountLock}`,
      'provider-work',
      `unlock:${accountLock}`,
      `unlock:${userLock}`,
      `unlock:${tenantLock}`,
      'release',
    ]);
  });

  it('bounds lock-acquisition deadlock retries and propagates the second failure', async () => {
    const tenantId = '00000000-0000-4000-8000-000000000001';
    const accountLock = metaAdvisoryLocks.accountKey('instagram', '99999');
    let releases = 0;
    let delays = 0;
    let providerWork = 0;
    let attempts = 0;
    const pool = {
      async connect() {
        return {
          async query(sql, params = []) {
            if (String(sql).includes('pg_advisory_unlock')) {
              return { rows: [{ pg_advisory_unlock: true }] };
            }
            if (String(sql).includes('pg_try_advisory_lock')) {
              if (params[0] === accountLock) {
                attempts += 1;
                throw Object.assign(new Error(`deadlock ${attempts}`), { code: '40P01' });
              }
              return { rows: [{ locked: true }] };
            }
            throw new Error(`unexpected query: ${sql}`);
          },
          release() { releases += 1; },
        };
      },
    };

    await assert.rejects(
      social.withMetaConnectionLockRetry(
        tenantId,
        (client) => metaAdvisoryLocks.withSessionLocks(
          client,
          [accountLock],
          async () => { providerWork += 1; },
        ),
        pool,
        { maxAttempts: 2, retryDelay: async () => { delays += 1; } },
      ),
      (error) => error && error.code === '40P01' && error.message === 'deadlock 2',
    );
    assert.equal(attempts, 2);
    assert.equal(releases, 2);
    assert.equal(delays, 1);
    assert.equal(providerWork, 0);
  });
});

describe('shared Facebook Page subscription lifecycle', () => {
  const instagram = {
    platform: 'instagram',
    external_account_id: 'IG1',
    status: 'active',
    capabilities: { facebook_page_id: 'PAGE1' },
  };

  it('locks both the Instagram account and its linked Facebook Page', () => {
    assert.deepEqual(
      social.metaMutationLockContext({ existingRows: [instagram] }).accounts,
      [
        { platform: 'instagram', accountId: 'IG1' },
        { platform: 'facebook', accountId: 'PAGE1' },
      ],
    );
    assert.equal(social.metaSubscriptionPageId(instagram), 'PAGE1');
  });

  it('preserves a shared Page subscription for active and token-expired siblings', () => {
    assert.equal(social.metaSiblingUsesPage(instagram, 'PAGE1'), true);
    assert.equal(social.metaSiblingUsesPage({ ...instagram, status: 'token_expired' }, 'PAGE1'), true);
    assert.equal(social.metaSiblingUsesPage({ ...instagram, status: 'revoked' }, 'PAGE1'), false);
    assert.equal(social.metaSiblingUsesPage(instagram, 'PAGE2'), false);
  });
});

describe('social inbox action capabilities', () => {
  const facebookReady = {
    connection_scopes: social.FACEBOOK_REQUIRED_PERMISSIONS,
    connection_subscribed_fields: social.FACEBOOK_SUBSCRIBED_FIELDS,
    connection_capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
    connection_token_set: true,
    connection_last_error: null,
    has_comment_target: true,
    has_message_target: true,
  };
  const instagramReady = {
    connection_scopes: [
      ...social.INSTAGRAM_REQUIRED_PERMISSIONS,
      ...social.INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
    ],
    connection_subscribed_fields: social.INSTAGRAM_SUBSCRIBED_FIELDS,
    connection_capabilities: { page_tasks: ['MESSAGING'] },
    connection_token_set: true,
    connection_last_error: null,
    has_comment_target: true,
    has_message_target: true,
  };
  const instagramBusinessReady = {
    connection_scopes: social.INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS,
    connection_subscribed_fields: social.INSTAGRAM_BUSINESS_SUBSCRIBED_FIELDS,
    connection_capabilities: { instagram_auth_variant: 'instagram_business' },
    connection_token_set: true,
    connection_last_error: null,
    has_comment_target: true,
    has_message_target: true,
  };

  it('allows direct Instagram messages without Page scopes or tasks', () => {
    const now = Date.parse('2026-07-11T12:00:00.000Z');
    const dm = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'dm', context: {},
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramBusinessReady,
    }, 'active', now);
    assert.equal(dm.canReply, true);
    assert.equal(dm.canReact, true);
  });

  // `instagram_business_manage_comments` is withheld pending App Review. A
  // comment thread must still arrive and render — only its reply action is
  // withheld — and granting the scope back must restore the reply with no
  // other change.
  it('withholds the direct Instagram comment reply until its scope is granted', () => {
    const now = Date.parse('2026-07-11T12:00:00.000Z');
    const comment = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'comment', context: {},
      ...instagramBusinessReady,
    }, 'active', now);
    assert.equal(comment.canReply, false);
    assert.equal(comment.replyBlocker, 'permission_not_ready');

    const granted = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'comment', context: {},
      ...instagramBusinessReady,
      connection_scopes: [
        ...instagramBusinessReady.connection_scopes,
        'instagram_business_manage_comments',
      ],
    }, 'active', now);
    assert.equal(granted.canReply, true);
    assert.equal(granted.canReact, false);
  });

  it('allows Instagram messaging replies/reactions but not public-media mentions', () => {
    const now = Date.parse('2026-07-11T12:00:00.000Z');
    const dm = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'dm', context: {},
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramReady,
    }, 'active', now);
    assert.equal(dm.canReply, true);
    assert.equal(dm.canReact, true);

    const publicMention = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'mention', context: { reply_supported: false },
      ...instagramReady,
    }, 'active', now);
    assert.equal(publicMention.canReply, false);
    assert.equal(publicMention.canReact, false);
  });

  it('keeps legacy story messaging actionable and disables actions when disconnected', () => {
    const now = Date.parse('2026-07-11T12:00:00.000Z');
    const legacyStory = {
      platform: 'instagram',
      channel_kind: 'mention',
      context: { messaging_surface: true },
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramReady,
    };
    const active = social.socialThreadCapabilities(legacyStory, 'active', now);
    assert.equal(active.messagingSurface, true);
    assert.equal(active.canReply, true);
    assert.equal(active.canReact, true);

    const disconnected = social.socialThreadCapabilities(legacyStory, 'token_expired', now);
    assert.equal(disconnected.canReply, false);
    assert.equal(disconnected.replyBlocker, 'connection_not_ready');
  });

  // `pages_read_user_content` + `pages_manage_engagement` are withheld pending
  // App Review, so the shipped scope set must not advertise a comment reply or
  // like. Granting both back must restore them with no other change.
  it('withholds Facebook comment replies and likes until their scopes are granted', () => {
    const comment = social.socialThreadCapabilities({
      platform: 'facebook', channel_kind: 'comment', context: {},
      ...facebookReady,
    }, 'active');
    assert.equal(comment.canReply, false);
    assert.equal(comment.canReact, false);
    assert.equal(comment.replyBlocker, 'permission_not_ready');

    const granted = social.socialThreadCapabilities({
      platform: 'facebook', channel_kind: 'comment', context: {},
      ...facebookReady,
      connection_scopes: [
        ...facebookReady.connection_scopes,
        ...social.FACEBOOK_WITHHELD_COMMENT_SCOPES,
      ],
      connection_capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
    }, 'active');
    assert.equal(granted.canReply, true);
    assert.equal(granted.canReact, true);
  });

  it('closes Instagram DM actions after the standard messaging window', () => {
    const capabilities = social.socialThreadCapabilities({
      platform: 'instagram',
      channel_kind: 'dm',
      context: {},
      last_inbound_at: '2026-07-09T11:59:59.000Z',
      ...instagramReady,
    }, 'active', Date.parse('2026-07-11T12:00:00.000Z'));
    assert.equal(capabilities.canReply, false);
    assert.equal(capabilities.canReact, false);
    assert.equal(capabilities.replyBlocker, 'messaging_window_closed');
  });

  it('blocks actions when the action permission/subscription is incomplete', () => {
    const capabilities = social.socialThreadCapabilities({
      platform: 'facebook', channel_kind: 'comment', context: {},
      ...facebookReady,
      // Start from the fully granted set so removing one scope is what fails,
      // rather than the withheld set failing for an unrelated reason.
      connection_scopes: [
        ...facebookReady.connection_scopes,
        ...social.FACEBOOK_WITHHELD_COMMENT_SCOPES,
      ].filter((scope) => scope !== 'pages_manage_engagement'),
      connection_capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
    }, 'active');
    assert.equal(capabilities.canReply, false);
    assert.equal(capabilities.canReact, false);
    assert.equal(capabilities.replyBlocker, 'permission_not_ready');
  });

  it('gates Instagram messaging on Page metadata/task and comments on engagement', () => {
    const now = Date.parse('2026-07-11T12:00:00.000Z');
    const dmWithoutMetadata = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'dm', context: {},
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramReady,
      connection_scopes: instagramReady.connection_scopes
        .filter((scope) => scope !== 'pages_manage_metadata'),
    }, 'active', now);
    assert.equal(dmWithoutMetadata.canReply, false);
    assert.equal(dmWithoutMetadata.replyBlocker, 'permission_not_ready');

    const dmWithoutTask = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'dm', context: {},
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramReady,
      connection_capabilities: { page_tasks: [] },
    }, 'active', now);
    assert.equal(dmWithoutTask.canReply, false);

    const commentWithoutEngagement = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'comment', context: {},
      ...instagramReady,
      connection_scopes: instagramReady.connection_scopes
        .filter((scope) => scope !== 'pages_read_engagement'),
    }, 'active', now);
    assert.equal(commentWithoutEngagement.canReply, false);
    assert.equal(commentWithoutEngagement.replyBlocker, 'permission_not_ready');

    const commentWithoutPageList = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'comment', context: {},
      ...instagramReady,
      connection_scopes: instagramReady.connection_scopes
        .filter((scope) => scope !== 'pages_show_list'),
    }, 'active', now);
    assert.equal(commentWithoutPageList.canReply, false);
    assert.equal(commentWithoutPageList.replyBlocker, 'permission_not_ready');
  });

  // Scoped with the withheld comment permissions granted so this proves the
  // missing-target contract, not the withheld-permission one above.
  it('does not advertise actions for a Facebook reaction-only thread', () => {
    const capabilities = social.socialThreadCapabilities({
      platform: 'facebook', channel_kind: 'comment', context: {},
      ...facebookReady,
      connection_scopes: [
        ...facebookReady.connection_scopes,
        ...social.FACEBOOK_WITHHELD_COMMENT_SCOPES,
      ],
      connection_capabilities: { page_tasks: ['MESSAGING', 'MODERATE', 'ADVERTISE'] },
      has_comment_target: false,
    }, 'active');
    assert.equal(capabilities.canReply, false);
    assert.equal(capabilities.canReact, false);
    assert.equal(capabilities.replyBlocker, 'reply_target_missing');
    assert.equal(capabilities.reactionBlocker, 'reaction_target_missing');
  });

  it('blocks an otherwise active connection when readiness has an error', () => {
    const capabilities = social.socialThreadCapabilities({
      platform: 'instagram', channel_kind: 'dm', context: {},
      last_inbound_at: '2026-07-11T11:00:00.000Z',
      ...instagramReady,
      connection_last_error: 'subscription failed',
    }, 'active', Date.parse('2026-07-11T12:00:00.000Z'));
    assert.equal(capabilities.canReply, false);
    assert.equal(capabilities.replyBlocker, 'connection_not_ready');
  });
});
