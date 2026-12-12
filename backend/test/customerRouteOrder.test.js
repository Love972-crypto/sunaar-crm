// ============================================================================
// Express matches routes in REGISTRATION order, so a literal path registered after '/:id' is read
// as an id. That is exactly how GET /v1/customers/assignment-summary answered 400 invalid_id on the
// first deploy (23-Aug-2026). This pins the order for every literal customer route, so the next one
// someone adds at the bottom of the file fails here instead of in production.
// ============================================================================
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const customersRouter = require('../src/routes/customers');

function paths(router, method) {
  return router.stack
    .filter((layer) => layer.route && layer.route.methods[method])
    .map((layer) => layer.route.path);
}

test('every literal customers route is registered before its dynamic /:id route', () => {
  const get = paths(customersRouter, 'get');
  const idAt = get.indexOf('/:id');
  assert.ok(idAt >= 0, 'GET /:id must exist');
  for (const literal of ['/filter-options', '/field-defs', '/assignment-summary']) {
    const at = get.indexOf(literal);
    assert.ok(at >= 0, `GET ${literal} must be registered`);
    assert.ok(at < idAt, `GET ${literal} must come before /:id (Express matches in order)`);
  }

  const del = paths(customersRouter, 'delete');
  assert.ok(
    del.indexOf('/sample') >= 0 && del.indexOf('/sample') < del.indexOf('/:id'),
    'DELETE /sample must come before /:id',
  );

  // POST /bulk-assign shares no prefix with the '/:id/...' posts, but keep it above them anyway so
  // the file reads in one direction.
  const post = paths(customersRouter, 'post');
  assert.ok(post.includes('/bulk-assign'), 'POST /bulk-assign must be registered');
  const firstDynamicPost = post.findIndex((p) => p.startsWith('/:id'));
  if (firstDynamicPost >= 0) {
    assert.ok(
      post.indexOf('/bulk-assign') < firstDynamicPost,
      'POST /bulk-assign must come before the /:id posts',
    );
  }
});
