'use strict';

process.env.META_APP_ID = process.env.META_APP_ID || 'test-meta-app';
process.env.META_INSTAGRAM_APP_ID = process.env.META_INSTAGRAM_APP_ID || 'test-instagram-app';
process.env.META_INSTAGRAM_APP_SECRET = process.env.META_INSTAGRAM_APP_SECRET || 'test-instagram-secret';
const { describe, it, afterEach } = require('node:test');
const assert = require('node:assert/strict');

const metaGraph = require('../src/services/metaGraph');
const realFetch = global.fetch;
afterEach(() => { global.fetch = realFetch; });

function mockGraph(body = { success: true }) {
  const calls = [];
  global.fetch = async (url, options = {}) => {
    calls.push({ url: String(url), options });
    return { ok: true, status: 200, json: async () => body };
  };
  return calls;
}

describe('Meta social Graph request shapes', () => {
  it('exchanges Instagram Business Login tokens and keeps app subject separate from account id', async () => {
    const calls = [];
    const replies = [
      { data: [{
        access_token: 'short-token', user_id: 'APP_SCOPED_1',
        permissions: 'instagram_business_basic,instagram_business_manage_messages,instagram_business_manage_comments',
      }] },
      { access_token: 'long-token', token_type: 'bearer', expires_in: 5184000 },
      { data: [{
        id: 'APP_SCOPED_1', user_id: 'IG_ACCOUNT_1', username: 'anvatrix_demo',
        name: 'Anvatrix Demo', account_type: 'BUSINESS', profile_picture_url: 'https://cdn.example/ig.jpg',
      }] },
    ];
    global.fetch = async (url, options = {}) => {
      calls.push({ url: String(url), options });
      return { ok: true, status: 200, json: async () => replies.shift() };
    };

    const short = await metaGraph.exchangeInstagramBusinessCode({
      code: 'one-use-code',
      redirectUri: 'https://crmapi.example/v1/social/instagram/oauth/callback',
    });
    assert.equal(calls[0].url, 'https://api.instagram.com/oauth/access_token');
    assert.equal(calls[0].options.method, 'POST');
    assert.equal(calls[0].options.body.get('client_secret'), 'test-instagram-secret');
    assert.equal(calls[0].options.body.get('code'), 'one-use-code');
    assert.deepEqual(short.permissions, [
      'instagram_business_basic',
      'instagram_business_manage_messages',
      'instagram_business_manage_comments',
    ]);
    const long = await metaGraph.exchangeInstagramLongLivedToken(short.accessToken);
    assert.equal(new URL(calls[1].url).hostname, 'graph.instagram.com');
    assert.equal(calls[1].options.method, 'GET');
    assert.equal(new URL(calls[1].url).searchParams.get('grant_type'), 'ig_exchange_token');
    const identity = await metaGraph.fetchInstagramBusinessIdentity(long.accessToken);
    assert.match(new URL(calls[2].url).pathname, /\/v26\.0\/me$/);
    assert.equal(calls[2].options.method, 'GET');
    assert.equal(calls[2].options.headers.Authorization, 'Bearer long-token');
    assert.equal(identity.id, 'APP_SCOPED_1');
    assert.equal(identity.userId, 'IG_ACCOUNT_1');
  });

  it('uses graph.instagram.com for direct subscriptions, history, profiles and actions', async () => {
    const calls = mockGraph({ success: true });
    await metaGraph.subscribeInstagramBusinessFields('IG1', 'ig-token');
    await metaGraph.unsubscribeAccount('IG1', 'ig-token', { authVariant: 'instagram_business' });
    await metaGraph.sendInstagramMessage('IG1', 'USER1', 'Hello', 'ig-token', {
      authVariant: 'instagram_business',
    });
    await metaGraph.replyInstagramComment('COMMENT1', 'Thanks', 'ig-token', {
      authVariant: 'instagram_business',
    });
    for (const call of calls) assert.equal(new URL(call.url).hostname, 'graph.instagram.com');
    // Direct mode keeps the IG professional account as the /messages root.
    assert.match(new URL(calls[2].url).pathname, /\/v26\.0\/IG1\/messages$/);
    assert.deepEqual(
      new URLSearchParams(calls[0].options.body).get('subscribed_fields').split(','),
      ['comments', 'messages'],
    );
    assert.equal(calls[1].options.method, 'DELETE');

    global.fetch = async (url, options = {}) => {
      calls.push({ url: String(url), options });
      return { ok: true, status: 200, json: async () => ({ data: [] }) };
    };
    await metaGraph.fetchConversationPage({
      pageId: 'IG1', platform: 'instagram', pageToken: 'ig-token',
      authVariant: 'instagram_business',
    });
    const historyUrl = new URL(calls[4].url);
    assert.equal(historyUrl.hostname, 'graph.instagram.com');
    assert.match(historyUrl.pathname, /\/v26\.0\/me\/conversations$/);
  });

  it('sends a page-linked Instagram DM through the linked Page messages edge', async () => {
    const calls = mockGraph({ message_id: 'm1' });
    await metaGraph.sendInstagramMessage('IG1', 'USER1', 'Hello', 'token', {
      facebookPageId: 'PAGE9',
    });
    // Meta rejects the IG account id on graph.facebook.com — the Page id (or
    // /me via the Page token on a legacy row) is the only valid /messages root.
    await metaGraph.sendInstagramMessage('IG1', 'USER1', 'Hello', 'token');
    const withPage = new URL(calls[0].url);
    assert.equal(withPage.hostname, 'graph.facebook.com');
    assert.match(withPage.pathname, /\/PAGE9\/messages$/);
    const fallback = new URL(calls[1].url);
    assert.equal(fallback.hostname, 'graph.facebook.com');
    assert.match(fallback.pathname, /\/me\/messages$/);
    assert.doesNotMatch(calls[0].url, /\/IG1\/messages/);
    assert.deepEqual(JSON.parse(calls[0].options.body), {
      recipient: { id: 'USER1' }, message: { text: 'Hello' },
    });
  });

  it('replies to the server-selected Instagram comment', async () => {
    const calls = mockGraph({ id: 'reply1' });
    await metaGraph.replyInstagramComment('COMMENT1', 'Thanks', 'token');
    assert.match(calls[0].url, /\/COMMENT1\/replies$/);
    assert.equal(JSON.parse(calls[0].options.body).message, 'Thanks');
  });

  it('reacts to an Instagram message through the supported Send API shape', async () => {
    const calls = mockGraph({ recipient_id: 'USER1' });
    await metaGraph.reactInstagramMessage('IG1', 'USER1', 'MESSAGE1', 'token', {
      facebookPageId: 'PAGE9',
    });
    await metaGraph.reactInstagramMessage('IG1', 'USER1', 'MESSAGE1', 'token');
    assert.match(new URL(calls[0].url).pathname, /\/PAGE9\/messages$/);
    assert.match(new URL(calls[1].url).pathname, /\/me\/messages$/);
    assert.equal(new URL(calls[0].url).hostname, 'graph.facebook.com');
    assert.deepEqual(JSON.parse(calls[0].options.body), {
      recipient: { id: 'USER1' },
      sender_action: 'react',
      payload: { message_id: 'MESSAGE1', reaction: 'love' },
    });
  });

  it('captures Meta code, subcode and fbtrace id on a definitive send rejection', async () => {
    global.fetch = async () => ({
      ok: false,
      status: 400,
      headers: { get: (name) => (name === 'retry-after' ? '30' : null) },
      json: async () => ({ error: {
        message: 'This message is sent outside of allowed window',
        code: 10, error_subcode: 2018278, fbtrace_id: 'AbCtrace1',
      } }),
    });
    await assert.rejects(
      () => metaGraph.sendInstagramMessage('IG1', 'USER1', 'Hello', 'token'),
      (error) => error instanceof metaGraph.GraphError
        && error.code === 10
        && error.subcode === 2018278
        && error.fbtraceId === 'AbCtrace1'
        && error.outcomeUnknown === false
        && error.retryAfterMs === 30000,
    );
  });

  it('activates linked Instagram through the Page edge using Page-valid fields only', async () => {
    const calls = mockGraph();
    await metaGraph.subscribeInstagramFields('PAGE1', 'token');
    await metaGraph.unsubscribeAccount('PAGE1', 'token');
    assert.match(calls[0].url, /\/PAGE1\/subscribed_apps$/);
    assert.doesNotMatch(calls[0].url, /\/IG1\/subscribed_apps$/);
    const fields = new URLSearchParams(calls[0].options.body).get('subscribed_fields').split(',');
    assert.deepEqual(fields, metaGraph.INSTAGRAM_PAGE_SUBSCRIBED_FIELDS);
    for (const instagramOnlyField of [
      'messaging_seen', 'messaging_referral', 'comments', 'live_comments', 'mentions',
    ]) {
      assert.equal(fields.includes(instagramOnlyField), false);
    }
    assert.equal(calls[1].options.method, 'DELETE');
    assert.match(calls[1].url, /\/PAGE1\/subscribed_apps$/);
  });

  it('reads back the fields Meta actually persisted for this app', async () => {
    const calls = mockGraph({
      data: [{
        id: process.env.META_APP_ID || 'test-meta-app',
        subscribed_fields: ['messages', 'message_reactions', 'mention', 'feed', 'messages'],
      }],
    });
    const fields = await metaGraph.fetchSubscribedFields('PAGE1', 'token');
    assert.match(calls[0].url, /\/PAGE1\/subscribed_apps\?/);
    assert.match(calls[0].url, /fields=id%2Csubscribed_fields/);
    assert.equal(calls[0].options.headers.Authorization, 'Bearer token');
    assert.deepEqual(fields, ['messages', 'message_reactions', 'mention', 'feed']);
  });

  it('does not borrow subscription fields from another Meta app', async () => {
    mockGraph({
      data: [{
        id: 'different-meta-app',
        subscribed_fields: ['messages', 'comments', 'mentions'],
      }],
    });

    const fields = await metaGraph.fetchSubscribedFields('PAGE1', 'token');
    assert.deepEqual(fields, []);
  });

  it('falls back to the required direct fields when Meta lists our app without field detail', async () => {
    const calls = mockGraph({ data: [{ id: 'test-instagram-app' }] });
    const fields = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages', ' comments '],
    });
    assert.deepEqual(fields, ['comments', 'messages']);
    const url = new URL(calls[0].url);
    assert.equal(url.hostname, 'graph.instagram.com');
    assert.match(url.pathname, /\/v26\.0\/IG1\/subscribed_apps$/);
  });

  it('treats an empty direct field list as unlisted detail, not an unsubscribed account', async () => {
    mockGraph({ data: [{ id: 'test-instagram-app', subscribed_fields: [] }] });
    const fields = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages'],
    });
    assert.deepEqual(fields, ['comments', 'messages']);
  });

  it('accepts the unambiguous own-app row when the direct id namespace differs', async () => {
    mockGraph({ data: [{ id: 'app-scoped-999', subscribed_fields: ['comments', 'messages'] }] });
    const singleRow = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages'],
    });
    assert.deepEqual(singleRow, ['comments', 'messages']);

    // Meta may answer with the parent Meta app id instead of the Instagram app id.
    mockGraph({ data: [{ id: 'test-meta-app' }] });
    const parentNamespace = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages'],
    });
    assert.deepEqual(parentNamespace, ['comments', 'messages']);
  });

  it('refuses to borrow fields from multiple unmatched direct apps', async () => {
    mockGraph({
      data: [
        { id: 'foreign-1', subscribed_fields: ['messages'] },
        { id: 'foreign-2', subscribed_fields: ['comments'] },
      ],
    });
    const fields = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages'],
    });
    assert.deepEqual(fields, []);
  });

  it('reports an unsubscribed direct account honestly despite the fallback', async () => {
    mockGraph({ data: [] });
    const fields = await metaGraph.fetchSubscribedFields('IG1', 'ig-token', {
      authVariant: 'instagram_business',
      fallbackFields: ['comments', 'messages'],
    });
    assert.deepEqual(fields, []);
  });

  it('never applies the direct fallback to the Page-linked readback', async () => {
    mockGraph({ data: [{ id: 'different-meta-app', subscribed_fields: ['messages'] }] });
    const fields = await metaGraph.fetchSubscribedFields('PAGE1', 'token', {
      fallbackFields: ['messages'],
    });
    assert.deepEqual(fields, []);
  });

  it('fetches a Messenger PSID profile with the Page token in a bearer header', async () => {
    const calls = mockGraph({
      id: 'PSID1', name: 'Asha Mehta', first_name: 'Asha', last_name: 'Mehta',
      profile_pic: 'https://cdn.example/fb.jpg',
    });
    const profile = await metaGraph.fetchSocialUserProfile('facebook', 'PSID1', 'page-token');
    const url = new URL(calls[0].url);
    assert.equal(url.hostname, 'graph.facebook.com');
    assert.match(url.pathname, /\/PSID1$/);
    assert.equal(url.searchParams.get('fields'), 'id,name,first_name,last_name,profile_pic');
    assert.equal(calls[0].options.headers.Authorization, 'Bearer page-token');
    assert.deepEqual(profile, {
      id: 'PSID1', displayName: 'Asha Mehta', username: null,
      avatarUrl: 'https://cdn.example/fb.jpg', isVerified: false,
    });
  });

  it('maps a linked-Instagram messaging profile without requesting contact data', async () => {
    const calls = mockGraph({
      id: 'IGSID1', name: 'Ravi Shah', username: 'ravi',
      profile_pic: 'https://cdn.example/ig.jpg', is_verified_user: true,
    });
    const profile = await metaGraph.fetchSocialUserProfile('instagram', 'IGSID1', 'page-token');
    const url = new URL(calls[0].url);
    assert.match(url.pathname, /\/IGSID1$/);
    assert.equal(url.searchParams.get('fields'), 'id,name,username,profile_pic,is_verified_user');
    assert.equal(url.searchParams.has('access_token'), false);
    assert.deepEqual(profile, {
      id: 'IGSID1', displayName: 'Ravi Shah', username: 'ravi',
      avatarUrl: 'https://cdn.example/ig.jpg', isVerified: true,
    });
  });

  it('hydrates a stable Instagram commenter id from the comment node', async () => {
    const calls = mockGraph({
      id: 'COMMENT1',
      from: { id: 'IGSID1', username: 'asha', name: 'Asha Mehta' },
    });
    const actor = await metaGraph.fetchInstagramCommentActor('COMMENT1', 'page-token');
    const url = new URL(calls[0].url);
    assert.match(url.pathname, /\/COMMENT1$/);
    assert.equal(url.searchParams.get('fields'), 'id,from');
    assert.equal(url.searchParams.has('access_token'), false);
    assert.equal(calls[0].options.headers.Authorization, 'Bearer page-token');
    assert.deepEqual(actor, {
      commentId: 'COMMENT1', actorId: 'IGSID1', username: 'asha', displayName: 'Asha Mehta',
    });
  });

  it('distinguishes expired tokens from OAuth permission errors', () => {
    assert.equal(metaGraph.isTokenError(new metaGraph.GraphError('permission denied', {
      status: 400, code: 10, fbType: 'OAuthException',
    })), false);
    assert.equal(metaGraph.isTokenError(new metaGraph.GraphError('permission denied', {
      status: 400, code: 200, fbType: 'OAuthException',
    })), false);
    assert.equal(metaGraph.isTokenError(new metaGraph.GraphError('expired', {
      status: 400, code: 190, fbType: 'IGApiException',
    })), true);
    assert.equal(metaGraph.isTokenError(new metaGraph.GraphError('unauthorized', {
      status: 401,
    })), true);
    assert.equal(metaGraph.isTokenError(new metaGraph.GraphError('generic OAuth rejection', {
      status: 400, fbType: 'OAuthException',
    })), false);
  });

  it('lists both Messenger and linked-Instagram conversations from the Facebook Page node', async () => {
    const calls = mockGraph({
      data: [{ id: 'THREAD1', updated_time: '2026-07-10T10:00:00+0000' }],
      paging: { cursors: { after: 'opaque-next' }, next: 'https://graph.example/next' },
    });
    const result = await metaGraph.fetchConversationPage({
      pageId: 'PAGE1', platform: 'instagram', pageToken: 'page-token', after: 'opaque-before',
    });
    const url = new URL(calls[0].url);
    assert.match(url.pathname, /\/PAGE1\/conversations$/);
    assert.equal(url.searchParams.get('platform'), 'instagram');
    assert.equal(url.searchParams.get('after'), 'opaque-before');
    assert.equal(url.searchParams.get('limit'), '1');
    assert.equal(url.searchParams.has('access_token'), false);
    assert.equal(calls[0].options.headers.Authorization, 'Bearer page-token');
    assert.equal(result.after, 'opaque-next');
    assert.equal(result.hasNext, true);

    await metaGraph.fetchConversationPage({
      pageId: 'PAGE1', platform: 'facebook', pageToken: 'page-token',
    });
    assert.equal(new URL(calls[1].url).searchParams.get('platform'), 'messenger');
  });

  it('requests a bounded message index and then provider message detail without a token URL', async () => {
    const calls = mockGraph({
      id: 'THREAD1',
      participants: { data: [{ id: 'PAGE1' }, { id: 'PSID1', name: 'Asha' }] },
      messages: { data: [{ id: 'MID1', created_time: '2026-07-10T10:00:00+0000' }] },
    });
    const index = await metaGraph.fetchConversationMessages({
      conversationId: 'THREAD1', pageToken: 'page-token', limit: 999,
    });
    let url = new URL(calls[0].url);
    assert.match(url.pathname, /\/THREAD1$/);
    assert.match(url.searchParams.get('fields'), /messages\.limit\(20\)/);
    assert.equal(url.searchParams.has('access_token'), false);
    assert.equal(index.messages[0].id, 'MID1');

    global.fetch = async (requestUrl, options = {}) => {
      calls.push({ url: String(requestUrl), options });
      return {
        ok: true,
        status: 200,
        json: async () => ({
          id: 'MID1', created_time: '2026-07-10T10:00:00+0000',
          from: { id: 'PSID1' }, to: { data: [{ id: 'PAGE1' }] }, message: 'Hello',
        }),
      };
    };
    const detail = await metaGraph.fetchMessageDetails({ messageId: 'MID1', pageToken: 'page-token' });
    url = new URL(calls[1].url);
    assert.match(url.searchParams.get('fields'), /attachments/);
    assert.equal(url.searchParams.has('access_token'), false);
    assert.equal(detail.message.message, 'Hello');
  });

  it('marks a transport failure as provider-outcome-unknown', async () => {
    global.fetch = async () => { throw new Error('socket reset'); };
    await assert.rejects(
      () => metaGraph.sendInstagramMessage('IG1', 'USER1', 'Hello', 'token'),
      (error) => error instanceof metaGraph.GraphError
        && error.status === 502
        && error.outcomeUnknown === true,
    );
  });

  it('marks a Graph 5xx as uncertain but an explicit 4xx as rejected', async () => {
    global.fetch = async () => ({
      ok: false, status: 503, json: async () => ({ error: { message: 'upstream' } }),
    });
    await assert.rejects(
      () => metaGraph.replyInstagramComment('COMMENT1', 'Thanks', 'token'),
      (error) => error.outcomeUnknown === true && error.status === 503,
    );

    global.fetch = async () => ({
      ok: false, status: 400, json: async () => ({ error: { message: 'bad request', code: 100 } }),
    });
    await assert.rejects(
      () => metaGraph.replyInstagramComment('COMMENT1', 'Thanks', 'token'),
      (error) => error.outcomeUnknown === false && error.status === 400,
    );
  });

  it('carries Meta retry and transient metadata into history recovery', async () => {
    global.fetch = async () => ({
      ok: false,
      status: 429,
      headers: { get: (name) => (name === 'retry-after' ? '120' : null) },
      json: async () => ({ error: {
        message: 'rate limited', code: 4, error_subcode: 99, is_transient: true,
      } }),
    });
    await assert.rejects(
      () => metaGraph.fetchConversationPage({
        pageId: 'PAGE1', platform: 'facebook', pageToken: 'page-token',
      }),
      (error) => error.status === 429
        && error.code === 4
        && error.subcode === 99
        && error.isTransient === true
        && error.retryAfterMs === 120000,
    );
  });
});
