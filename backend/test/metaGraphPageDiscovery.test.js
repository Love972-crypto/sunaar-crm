'use strict';

process.env.META_APP_ID = process.env.META_APP_ID || 'test-meta-app';
process.env.META_APP_SECRET = process.env.META_APP_SECRET || 'test-meta-secret';
const { describe, it, afterEach } = require('node:test');
const assert = require('node:assert/strict');

const metaGraph = require('../src/services/metaGraph');
const realFetch = global.fetch;
afterEach(() => { global.fetch = realFetch; });

// /me/accounts hides Pages owned through a Business portfolio unless the token carries
// business_management (Graph API v17.0 changelog, "User Accounts"). These tests pin the
// recovery path: debug_token granular_scopes -> pages_show_list target_ids -> direct Page read.
function routeGraph(routes) {
  const calls = [];
  global.fetch = async (url, options = {}) => {
    const s = String(url);
    calls.push({ url: s, options });
    for (const [pattern, body] of routes) {
      if (s.includes(pattern)) {
        if (body && body.__status) {
          return { ok: false, status: body.__status, json: async () => body.__body || {} };
        }
        return { ok: true, status: 200, json: async () => body };
      }
    }
    throw new Error(`unexpected graph call: ${s}`);
  };
  return calls;
}

describe('managed page discovery with Login for Business tokens', () => {
  it('recovers a business-owned page hidden from /me/accounts via granular scopes', async () => {
    const calls = routeGraph([
      ['/me/accounts', { data: [] }],
      ['/debug_token', {
        data: {
          granular_scopes: [
            { scope: 'pages_show_list', target_ids: ['PAGE1'] },
            { scope: 'pages_messaging', target_ids: ['PAGE1'] },
            { scope: 'pages_manage_ads', target_ids: ['PAGE1'] },
            { scope: 'ads_management' },
          ],
        },
      }],
      ['/PAGE1', { id: 'PAGE1', name: 'Anvatrix', access_token: 'page-token-1' }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token');
    assert.equal(pages.length, 1);
    assert.equal(pages[0].id, 'PAGE1');
    assert.equal(pages[0].accessToken, 'page-token-1');
    // tasks[] only exists on the /me/accounts edge; recovered pages gate on the actual grants.
    assert.deepEqual(pages[0].tasks.sort(), ['ADVERTISE', 'MESSAGING']);

    const debugCall = calls.find((c) => c.url.includes('/debug_token'));
    // The inspected token is the input_token param; the caller credential is the app token.
    assert.equal(new URL(debugCall.url).searchParams.get('input_token'), 'user-token');
    assert.equal(
      debugCall.options.headers.Authorization,
      'Bearer test-meta-app|test-meta-secret',
    );
    const pageCall = calls.find((c) => /\/PAGE1\?/.test(c.url));
    assert.equal(pageCall.options.headers.Authorization, 'Bearer user-token');
    // The Page node has no tasks field — requesting it would error with (#100).
    assert.doesNotMatch(new URL(pageCall.url).searchParams.get('fields'), /tasks/);
  });

  it('merges granular-scope pages with /me/accounts results without duplicates', async () => {
    routeGraph([
      ['/me/accounts', {
        data: [{
          id: 'PAGE1', name: 'Visible Page', access_token: 'edge-token-1', tasks: ['MANAGE'],
        }],
      }],
      ['/debug_token', {
        data: {
          granular_scopes: [
            { scope: 'pages_show_list', target_ids: ['PAGE1', 'PAGE2'] },
            { scope: 'pages_messaging', target_ids: ['PAGE2'] },
          ],
        },
      }],
      ['/PAGE2', { id: 'PAGE2', name: 'Hidden Page', access_token: 'page-token-2' }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token');
    assert.deepEqual(pages.map((p) => p.id).sort(), ['PAGE1', 'PAGE2']);
    const visible = pages.find((p) => p.id === 'PAGE1');
    const hidden = pages.find((p) => p.id === 'PAGE2');
    // The edge's own tasks survive; only the recovered page derives from grants.
    assert.deepEqual(visible.tasks, ['MANAGE']);
    assert.equal(visible.accessToken, 'edge-token-1');
    assert.deepEqual(hidden.tasks, ['MESSAGING']);
    assert.equal(hidden.accessToken, 'page-token-2');
  });

  it('keeps /me/accounts results when debug_token inspection fails', async () => {
    routeGraph([
      ['/me/accounts', {
        data: [{ id: 'PAGE1', name: 'Visible Page', access_token: 'edge-token-1', tasks: ['MANAGE'] }],
      }],
      ['/debug_token', { __status: 400, __body: { error: { message: 'nope', code: 100 } } }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token');
    assert.equal(pages.length, 1);
    assert.equal(pages[0].id, 'PAGE1');
  });

  it('returns an empty list (caller no_pages) when nothing was granted anywhere', async () => {
    routeGraph([
      ['/me/accounts', { data: [] }],
      ['/debug_token', { data: { granular_scopes: [{ scope: 'ads_management' }] } }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token');
    assert.deepEqual(pages, []);
  });

  it('derives MESSAGING from instagram_manage_messages for the Instagram login config', async () => {
    // The Instagram Login for Business configuration never requests pages_messaging; the
    // person's instagram_manage_messages grant for the linked IG account is the messaging
    // consent that INSTAGRAM_REQUIRED_PAGE_TASKS (MESSAGING) must accept.
    routeGraph([
      ['/me/accounts', { data: [] }],
      ['/debug_token', {
        data: {
          granular_scopes: [
            { scope: 'pages_show_list', target_ids: ['PAGE1'] },
            { scope: 'pages_manage_metadata', target_ids: ['PAGE1'] },
            { scope: 'instagram_manage_messages', target_ids: ['IG9'] },
          ],
        },
      }],
      ['/PAGE1', {
        id: 'PAGE1',
        name: 'Anvatrix',
        access_token: 'page-token-1',
        instagram_business_account: { id: 'IG9', username: 'anvatrix' },
      }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token', { includeInstagram: true });
    assert.equal(pages.length, 1);
    assert.equal(pages[0].instagram.id, 'IG9');
    assert.deepEqual(pages[0].tasks, ['MESSAGING']);
  });

  it('skips a granted page whose direct read fails without dropping the rest', async () => {
    routeGraph([
      ['/me/accounts', { data: [] }],
      ['/debug_token', {
        data: {
          granular_scopes: [
            { scope: 'pages_show_list', target_ids: ['PAGE1', 'PAGE2'] },
            { scope: 'pages_messaging' },
          ],
        },
      }],
      ['/PAGE1', { __status: 403, __body: { error: { message: 'denied', code: 200 } } }],
      ['/PAGE2', { id: 'PAGE2', name: 'Readable Page', access_token: 'page-token-2' }],
    ]);

    const pages = await metaGraph.fetchManagedPages('user-token');
    assert.equal(pages.length, 1);
    assert.equal(pages[0].id, 'PAGE2');
    // pages_messaging without target_ids applies to every granted object.
    assert.deepEqual(pages[0].tasks, ['MESSAGING']);
  });
});
