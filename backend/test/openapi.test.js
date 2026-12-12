// ============================================================================
// Day-10 T4 — OpenAPI spec generation (PURE test, no DB / no network).
// ============================================================================
// Proves src/openapi.js produces a well-formed OpenAPI 3.1 document covering the
// Sprint-2 customer + task surface. Safe to run anywhere:
//
//   node --test test/openapi.test.js
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { buildOpenApiDocument } = require('../src/openapi');

describe('OpenAPI spec (Day-10 T4)', () => {
  const doc = buildOpenApiDocument();

  it('is an OpenAPI 3.1 document with info + servers', () => {
    assert.equal(doc.openapi, '3.1.0');
    assert.equal(doc.info.title, 'Anvatrix AI CRM API');
    assert.ok(doc.info.version, 'info.version present');
    assert.ok(Array.isArray(doc.servers) && doc.servers.length > 0, 'servers listed');
  });

  it('documents every Sprint-2 path', () => {
    const expected = [
      '/v1/customers',
      '/v1/customers/{id}',
      '/v1/customers/{id}/stage',
      '/v1/customers/{id}/tasks',
      '/v1/tasks',
      '/v1/tasks/{id}',
    ];
    for (const p of expected) {
      assert.ok(doc.paths[p], `missing documented path: ${p}`);
    }
  });

  it('documents the right verbs per path', () => {
    assert.ok(doc.paths['/v1/customers'].post, 'POST /v1/customers');
    assert.ok(doc.paths['/v1/customers'].get, 'GET /v1/customers');
    assert.ok(doc.paths['/v1/customers/{id}'].get, 'GET /v1/customers/{id}');
    assert.ok(doc.paths['/v1/customers/{id}'].patch, 'PATCH /v1/customers/{id}');
    assert.ok(doc.paths['/v1/customers/{id}'].delete, 'DELETE /v1/customers/{id}');
    assert.ok(doc.paths['/v1/customers/{id}/stage'].post, 'POST .../stage');
    assert.ok(doc.paths['/v1/customers/{id}/tasks'].post, 'POST .../tasks');
    assert.ok(doc.paths['/v1/tasks'].get, 'GET /v1/tasks');
    assert.ok(doc.paths['/v1/tasks/{id}'].patch, 'PATCH /v1/tasks/{id}');
  });

  it('declares the bearer (JWT) security scheme and applies it globally', () => {
    const schemes = doc.components.securitySchemes;
    assert.ok(schemes && schemes.bearerAuth, 'bearerAuth security scheme present');
    assert.equal(schemes.bearerAuth.type, 'http');
    assert.equal(schemes.bearerAuth.scheme, 'bearer');
    assert.ok(
      Array.isArray(doc.security) && doc.security.some((s) => 'bearerAuth' in s),
      'global security requires bearerAuth'
    );
  });

  it('registers the request-body schemas generated from Zod', () => {
    const s = doc.components.schemas;
    for (const name of ['CustomerCreate', 'CustomerPatch', 'StageMove', 'TaskCreate', 'TaskPatch']) {
      assert.ok(s[name], `missing component schema: ${name}`);
    }
    // CustomerCreate.name is required (mirrors the Zod .min(1) on a non-optional field).
    assert.ok(
      Array.isArray(s.CustomerCreate.required) && s.CustomerCreate.required.includes('name'),
      'CustomerCreate requires "name"'
    );
  });

  it('wires request bodies into the create paths', () => {
    const body = doc.paths['/v1/customers'].post.requestBody;
    assert.ok(body.content['application/json'].schema, 'POST /v1/customers has a JSON body schema');
    const stageBody = doc.paths['/v1/customers/{id}/stage'].post.requestBody;
    assert.ok(stageBody.content['application/json'].schema, 'stage move has a JSON body schema');
  });
});
