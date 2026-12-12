// ============================================================================
// Day 138 — API version negotiation (Sprint 28). Pure unit tests for the middleware
// (middleware/apiVersion.js) + the transformer registry (services/apiVersions.js). No DB / server.
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { apiVersion } = require('../src/middleware/apiVersion');
const apiVersions = require('../src/services/apiVersions');

// Minimal req/res doubles for the middleware.
function fakeReqRes(headerVal) {
  const headers = {};
  if (headerVal !== undefined) headers['anvatrix-api-version'] = headerVal;
  const req = { headers };
  const res = {
    statusCode: 200,
    headersSet: {},
    body: null,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.body = b; return this; },
    setHeader(k, v) { this.headersSet[k] = v; },
  };
  return { req, res };
}

describe('apiVersion middleware', () => {
  it('defaults to LATEST when no header is present', () => {
    const { req, res } = fakeReqRes(undefined);
    let nexted = false;
    apiVersion(req, res, () => { nexted = true; });
    assert.equal(nexted, true);
    assert.equal(req.apiVersion, apiVersions.LATEST);
    assert.equal(req.apiVersionExplicit, false);
    assert.equal(res.headersSet['Anvatrix-Api-Version'], apiVersions.LATEST);
  });

  it('accepts a published version', () => {
    const { req, res } = fakeReqRes('2026-06-01');
    let nexted = false;
    apiVersion(req, res, () => { nexted = true; });
    assert.equal(nexted, true);
    assert.equal(req.apiVersion, '2026-06-01');
    assert.equal(req.apiVersionExplicit, true);
    assert.equal(res.headersSet['Anvatrix-Api-Version'], '2026-06-01');
  });

  it('rejects an unpublished version with 400 + the supported list', () => {
    const { req, res } = fakeReqRes('2025-01-01');
    let nexted = false;
    apiVersion(req, res, () => { nexted = true; });
    assert.equal(nexted, false, 'must NOT call next on a bad version');
    assert.equal(res.statusCode, 400);
    assert.equal(res.body.error, 'unsupported_api_version');
    assert.deepEqual(res.body.supported, apiVersions.VERSIONS);
  });

  it('treats a blank header as absent (→ LATEST)', () => {
    const { req, res } = fakeReqRes('   ');
    apiVersion(req, res, () => {});
    assert.equal(req.apiVersion, apiVersions.LATEST);
  });
});

describe('apiVersions.applyVersion', () => {
  const sub = { id: 'w1', name: 'x', event_types: ['customer.created', 'task.created'], is_active: true };

  it('is a no-op at LATEST (fast path)', () => {
    const out = apiVersions.applyVersion({ apiVersion: apiVersions.LATEST }, 'webhook_subscription', sub);
    assert.deepEqual(out.event_types, ['customer.created', 'task.created']);
    assert.equal(out.event_type, undefined);
  });

  it('downgrades event_types[] → event_type for 2026-06-01', () => {
    const out = apiVersions.applyVersion({ apiVersion: '2026-06-01' }, 'webhook_subscription', sub);
    assert.equal(out.event_type, 'customer.created');
    assert.equal(out.event_types, undefined, 'the array field is removed for the old version');
    // original is not mutated
    assert.deepEqual(sub.event_types, ['customer.created', 'task.created']);
  });

  it('maps an empty event_types[] to event_type: null at 2026-06-01', () => {
    const out = apiVersions.applyVersion({ apiVersion: '2026-06-01' }, 'webhook_subscription', { id: 'w2', event_types: [] });
    assert.equal(out.event_type, null);
  });

  it('defaults to LATEST (no-op) when req has no apiVersion', () => {
    const out = apiVersions.applyVersion({}, 'webhook_subscription', sub);
    assert.deepEqual(out.event_types, ['customer.created', 'task.created']);
  });

  it('is a no-op for an unknown resource', () => {
    const out = apiVersions.applyVersion({ apiVersion: '2026-06-01' }, 'something_else', { a: 1 });
    assert.deepEqual(out, { a: 1 });
  });
});
